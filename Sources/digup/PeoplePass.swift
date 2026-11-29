#if os(macOS)
import Foundation
import DigUpKit
import Darwin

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
            let process = Process()
            process.executableURL = URL(fileURLWithPath: runtime.python)
            process.arguments = [runtime.worker, "--index", directory.path, "--models", runtime.models, "--"] + roots
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.standardError
            process.standardError = FileHandle.standardError
            process.qualityOfService = .utility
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
                        if Date().timeIntervalSince(stopping) > 5 { kill(process.processIdentifier, SIGKILL) }
                    } else {
                        stopping = Date()
                        process.terminate()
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
            report(directory, "Face worker could not start: \(error). Run scripts/people-mac.sh again.")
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
