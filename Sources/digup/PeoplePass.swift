#if os(macOS) || os(Windows)
import Foundation
import DigUpKit
#if os(Windows)
import WinSDK
#else
import Darwin
#endif

/// Separate CPU process. It finishes the face pass before the semantic model
/// starts; the app may read and edit the WAL index throughout.
enum PeoplePass {
    private struct Runtime: Decodable {
        let python: String
        let worker: String
        let models: String
    }

    static func run(directory: URL, roots: [String], shouldStop: () -> Bool) -> Bool {
        guard PeopleStore.enabled(directory) else { return true }
        do {
            let runtime = try JSONDecoder().decode(Runtime.self, from: Data(contentsOf:
                directory.appendingPathComponent("people-runtime.json")))
            let cancel = directory.appendingPathComponent("people-cancel-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: cancel) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: runtime.python)
            process.arguments = [runtime.worker, "--index", directory.path, "--models", runtime.models,
                                 "--cancel-file", cancel.path, "--"] + roots
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.standardError
            process.standardError = FileHandle.standardError
            #if os(macOS)
            process.qualityOfService = .utility
            #endif
            // Avoid using every CPU core during the laptop backfill.
            process.environment = ProcessInfo.processInfo.environment.merging([
                "OPENBLAS_NUM_THREADS": "2", "OMP_NUM_THREADS": "2", "VECLIB_MAXIMUM_THREADS": "2",
                "PYTHONNOUSERSITE": "1"
            ]) { $1 }
            try process.run()
            var stopping: Date?
            while process.isRunning {
                if shouldStop() || !PeopleStore.enabled(directory) {
                    if let stopping {
                        #if os(Windows)
                        if Date().timeIntervalSince(stopping) > 1 {
                            if let handle = OpenProcess(DWORD(PROCESS_TERMINATE), false, DWORD(process.processIdentifier)) {
                                _ = TerminateProcess(handle, 75)
                                CloseHandle(handle)
                            }
                        }
                        #else
                        if Date().timeIntervalSince(stopping) > 5 { kill(process.processIdentifier, SIGKILL) }
                        #endif
                    } else {
                        stopping = Date()
                        // Windows terminate() is not a catchable POSIX SIGTERM.
                        // Let the worker checkpoint cooperatively before forcing exit.
                        try? Data().write(to: cancel, options: .atomic)
                        #if os(macOS)
                        process.terminate()
                        #endif
                    }
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            process.waitUntilExit()
            if stopping != nil || process.terminationStatus == 75 { return false }
            if process.terminationStatus != 0 {
                report(directory, "Face worker exited with status \(process.terminationStatus). See indexer.log; semantic search will continue.")
            }
        } catch {
            report(directory, "Face worker could not start: \(error). Check people-runtime.json and run the platform's People runtime setup again.")
        }
        return true
    }

    private static func report(_ directory: URL, _ message: String) {
        if let db = try? Database(path: directory.appendingPathComponent(IndexStore.mainFile).path) {
            try? db.execute("""
                CREATE TABLE IF NOT EXISTS people_state (
                    id INTEGER PRIMARY KEY CHECK(id=1), phase TEXT NOT NULL, done INTEGER NOT NULL,
                    total INTEGER NOT NULL, errors INTEGER NOT NULL, message TEXT NOT NULL
                )
                """)
            try? db.run("INSERT OR REPLACE INTO people_state VALUES(1,'error',0,0,1,?)", [.text(message)])
        }
    }
}
#endif
