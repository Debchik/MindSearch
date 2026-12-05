import Foundation

/// User-owned People data. The Python development worker writes observations to
/// the same WAL database as the crawler; every mutation below is local and atomic.
public struct PeopleGroup: Identifiable, Sendable, Equatable {
    public let id: Int64
    public let name: String?
    public let status: String
    public let count: Int
    public let files: Int
    public let reviewAfter: Double
    public let thumbnails: [Data]
}

public struct PeopleFace: Identifiable, Sendable {
    public let id: Int64
    public let path: String
    public let time: Double?
    public let thumb: Data
    public let manual: Bool
}

public struct PeopleSnapshot: Sendable {
    public var phase = "waiting"
    public var done = 0
    public var total = 0
    public var errors = 0
    public var message = ""
    public var groups: [PeopleGroup] = []
    public init() {}
}

public enum PeopleStore {
    public static func enabled(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("people-enabled").path)
    }

    public static func available(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("people-runtime.json").path)
    }

    public static func setEnabled(_ on: Bool, directory: URL) throws {
        let marker = directory.appendingPathComponent("people-enabled")
        if on {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: marker, options: .atomic)
        } else if enabled(directory) {
            try FileManager.default.removeItem(at: marker)
        }
    }

    private static func open(_ directory: URL) throws -> Database {
        try Database(path: directory.appendingPathComponent(IndexStore.mainFile).path)
    }

    public static func hasTable(_ db: Database, _ name: String) throws -> Bool {
        var found = false
        try db.query("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", [.text(name)]) { _ in found = true }
        return found
    }

    /// The fingerprint check keeps old observations out of review/search until a
    /// changed file has completed its new face pass.
    static let currentJoin = """
        JOIN files f ON f.id=p.file
        JOIN people_scans s ON s.file=f.id AND s.mtime=f.mtime AND s.size=f.size
        """

    // Desktop IPC must not expose thumbnails or paths from folders that have
    // just been removed, while the indexing helper is still pruning its index.
    // The temp table lives only on this read connection; no shared schema change.
    private static func prepareScope(_ db: Database, allowed: ((String) -> Bool)?) throws -> String {
        guard let allowed else { return "" }
        try db.execute("CREATE TEMP TABLE people_visible(id INTEGER PRIMARY KEY)")
        var ids: [Int64] = []
        try db.query("SELECT DISTINCT f.id,f.path FROM files f JOIN people_faces p ON p.file=f.id") {
            if let path = $0.text(1), allowed(path) { ids.append($0.int(0)) }
        }
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = ids[start..<min(start+200, ids.count)]
            let values = batch.map { _ in "(?)" }.joined(separator: ",")
            try db.run("INSERT INTO people_visible VALUES " + values, batch.map { .int($0) })
        }
        return " JOIN people_visible visible ON visible.id=f.id "
    }

    public static func snapshot(_ directory: URL, allowed: ((String) -> Bool)? = nil,
                                sampleGroups: Int = 24) throws -> PeopleSnapshot {
        var result = PeopleSnapshot()
        guard enabled(directory),
              FileManager.default.fileExists(atPath: directory.appendingPathComponent(IndexStore.mainFile).path)
        else { return result }
        let db = try open(directory)
        if try hasTable(db, "people_state") {
            try db.query("SELECT phase,done,total,errors,message FROM people_state WHERE id=1") {
                result.phase = $0.text(0) ?? "waiting"
                result.done = Int($0.int(1)); result.total = Int($0.int(2))
                result.errors = Int($0.int(3)); result.message = $0.text(4) ?? ""
            }
        }
        guard try hasTable(db, "people_groups"), try hasTable(db, "people_faces"),
              try hasTable(db, "people_scans") else { return result }
        let visible = try prepareScope(db, allowed: allowed)
        var records: [(Int64, String?, String, Int, Int, Double)] = []
        try db.query("""
            SELECT g.id,g.name,g.status,COUNT(*),COUNT(DISTINCT p.file),g.review_after
            FROM people_groups g JOIN people_faces p ON p.group_id=g.id
            \(currentJoin) \(visible)
            GROUP BY g.id ORDER BY COUNT(DISTINCT p.file) DESC,COUNT(*) DESC,g.id
            """) {
            records.append(($0.int(0),$0.text(1),$0.text(2) ?? "unknown",
                            Int($0.int(3)),Int($0.int(4)),$0.double(5)))
        }
        // Load sample crops only for the next few questions; the editor pages
        // through the rest, so refreshing thousands of groups stays cheap.
        for (i, record) in records.enumerated() {
            var thumbs: [Data] = []
            if i < sampleGroups || (record.2 == "unknown" && record.5 <= Date().timeIntervalSince1970
                          && !result.groups.contains(where: { $0.status == "unknown" && !$0.thumbnails.isEmpty && $0.reviewAfter <= Date().timeIntervalSince1970 })) {
                try db.query("""
                    SELECT p.thumb FROM people_faces p \(currentJoin) \(visible)
                    WHERE p.group_id=? ORDER BY p.quality DESC,p.id LIMIT 4
                    """, [.int(record.0)]) { if let data = $0.blob(0) { thumbs.append(data) } }
            }
            result.groups.append(PeopleGroup(id: record.0, name: record.1, status: record.2, count: record.3,
                files: record.4, reviewAfter: record.5, thumbnails: thumbs))
        }
        return result
    }

    public static func faces(_ directory: URL, group: Int64, offset: Int = 0,
                             allowed: ((String) -> Bool)? = nil) throws -> [PeopleFace] {
        let db = try open(directory)
        guard try hasTable(db, "people_faces"), try hasTable(db, "people_scans") else { return [] }
        let visible = try prepareScope(db, allowed: allowed)
        var rows: [PeopleFace] = []
        try db.query("""
            SELECT p.id,f.path,p.time,p.thumb,p.manual FROM people_faces p \(currentJoin) \(visible)
            WHERE p.group_id=? ORDER BY p.quality DESC,p.id LIMIT 60 OFFSET ?
            """, [.int(group), .int(Int64(max(0,offset)))]) {
            guard let thumb = $0.blob(3), let path = $0.text(1) else { return }
            rows.append(PeopleFace(id: $0.int(0), path: path, time: $0.isNull(2) ? nil : $0.double(2),
                                  thumb: thumb, manual: $0.int(4) != 0))
        }
        return rows
    }

    /// Validate IPC identifiers against current, in-scope observations.
    public static func canEdit(_ directory: URL, group: Int64, faces: [Int64]? = nil,
                               allowed: (String) -> Bool) throws -> Bool {
        guard enabled(directory), group > 0 else { return false }
        let db = try open(directory)
        guard try hasTable(db, "people_faces"), try hasTable(db, "people_scans") else { return false }
        var matching = Set<Int64>()
        try db.query("""
            SELECT p.id,f.path FROM people_faces p \(currentJoin) WHERE p.group_id=?
            """, [.int(group)]) {
            if let path = $0.text(1), allowed(path) { matching.insert($0.int(0)) }
        }
        if let faces { return !faces.isEmpty && Set(faces).isSubset(of: matching) }
        return !matching.isEmpty
    }

    /// Remove People data without removing the normal semantic index.
    /// The caller must disable People and stop its indexing helper first.
    public static func clear(_ directory: URL) throws {
        try setEnabled(false, directory: directory)
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(IndexStore.mainFile).path) else { return }
        let db = try open(directory)
        try db.execute("PRAGMA secure_delete=ON")
        try db.transaction {
            for table in ["people_faces", "people_groups", "people_scans", "people_state"] {
                if try hasTable(db, table) { try db.execute("DELETE FROM " + table) }
            }
        }
        try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    public static func label(_ directory: URL, group: Int64, name: String?, status: String) throws {
        let db = try open(directory)
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard ["unknown","named","ignored"].contains(status),
              status != "named" || !name.isEmpty else { return }
        try db.transaction {
            try db.run("UPDATE people_groups SET name=?,status=?,review_after=0 WHERE id=?",
                       [status == "named" ? .text(name) : .null,.text(status),.int(group)])
            try db.run("UPDATE people_faces SET manual=? WHERE group_id=?",
                       [.int(status == "unknown" ? 0 : 1),.int(group)])
        }
    }

    public static func snooze(_ directory: URL, group: Int64) throws {
        try open(directory).run("UPDATE people_groups SET review_after=? WHERE id=? AND status='unknown'",
                                [.double(Date().timeIntervalSince1970 + 86400),.int(group)])
    }

    /// Move selected observations to another group, or create a new group.
    /// Empty selection is not interpreted as 'all' (avoids accidental edits).
    public static func move(_ directory: URL, from: Int64, faces: [Int64], to: Int64?) throws {
        guard !faces.isEmpty, to != from else { return }
        let db = try open(directory)
        try db.transaction {
            let target: Int64
            if let to { target = to }
            else {
                try db.run("INSERT INTO people_groups DEFAULT VALUES")
                target = db.lastInsertID
            }
            for face in Set(faces) {
                try db.run("UPDATE people_faces SET group_id=?,manual=1 WHERE id=? AND group_id=?",
                           [.int(target),.int(face),.int(from)])
            }
            try db.run("DELETE FROM people_groups WHERE id=? AND NOT EXISTS (SELECT 1 FROM people_faces WHERE group_id=?)",
                       [.int(from),.int(from)])
        }
    }

    public static func merge(_ directory: URL, from: Int64, into: Int64) throws {
        guard from != into else { return }
        let db = try open(directory)
        try db.transaction {
            try db.run("UPDATE people_faces SET group_id=?,manual=1 WHERE group_id=?", [.int(into),.int(from)])
            try db.run("DELETE FROM people_groups WHERE id=?", [.int(from)])
        }
    }
}

public struct PeopleQuery: Sendable {
    public let ids: [Int64]
    public let scene: String

    /// Explicit person:"Name" or a whole known name in an ordinary query.
    /// Unrecognised explicit names deliberately return zero candidates.
    public static func parse(_ text: String, directory: URL) -> PeopleQuery? {
        guard PeopleStore.enabled(directory) else { return nil }
        let explicit = try? NSRegularExpression(pattern: #"(?i)\bperson:\s*"([^"]+)""#)
        let range = NSRange(text.startIndex..., in: text)
        let match = explicit?.firstMatch(in: text, range: range)
        let explicitName = match.flatMap { Range($0.range(at: 1), in: text) }.map { String(text[$0]) }
        var names: [(Int64,String)] = []
        if let db = try? Database(path: directory.appendingPathComponent(IndexStore.mainFile).path),
           (try? PeopleStore.hasTable(db, "people_groups")) == true {
            try? db.query("SELECT id,name FROM people_groups WHERE status='named' AND name IS NOT NULL ORDER BY length(name) DESC,id") {
                if let name = $0.text(1), !name.isEmpty { names.append(($0.int(0),name)) }
            }
        }
        if let explicitName, let match, let remove = Range(match.range, in: text) {
            let ids = names.filter { $0.1.compare(explicitName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }.map(\.0)
            return PeopleQuery(ids: ids, scene: text.replacingCharacters(in: remove, with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        for (_, name) in names {
            let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{N}])"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, range: range),
                  let remove = Range(match.range, in: text) else { continue }
            let ids = names.filter { $0.1.compare(name, options: .caseInsensitive) == .orderedSame }.map(\.0)
            return PeopleQuery(ids: ids, scene: text.replacingCharacters(in: remove, with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}
