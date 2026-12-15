import Foundation
import SQLite3

/// Ephemeral join keys only. The dashboard never needs Orca titles or message text.
struct OrcaSessionIndex {
    typealias Reference = SessionUsage.Reference
    private var conversations = [UUID: Reference]()
    private var claudeSessions = [UUID: Reference]()
    private var requests = [String: Reference]()
    private var ambiguous = Set<String>()
    private(set) var available = false

    func resolve(_ provider: String, event: String) -> Reference? {
        if provider == "claude" {
            if ambiguous.contains(event) { return nil }
            if let ref = requests[event] { return ref }
        }
        guard let split = event.firstIndex(of: ":"),
              let id = UUID(uuidString: String(event[..<split])) else { return nil }
        let stamp = event[event.index(after: split)...]
        if provider == "claude", UInt64(stamp) != nil { return claudeSessions[id] }
        guard provider == "codex", (Int64(stamp) ?? 0) > 0 ||
                (try? Date.ISO8601FormatStyle(includingFractionalSeconds: stamp.contains(".")).parse(String(stamp))) != nil
        else { return nil }
        return conversations[id]
    }

    private struct Key: Hashable { let provider: String; let id: UUID }
    private static func regular(_ file: URL) -> Bool {
        file.path == file.standardizedFileURL.path &&
            file.path == file.resolvingSymlinksInPath().path &&
            (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    static func load(database: URL, claudeRoot: URL, since: Date, enabled: Set<String>) -> Self {
        guard !enabled.isEmpty, regular(database) else { return Self() }
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(database.path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = pointer else {
            if let pointer { sqlite3_close(pointer) }
            return Self()
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK else { return Self() }
        let sql = """
            SELECT agent, session_id, cwd, CASE WHEN agent='claude' THEN file_path END
            FROM sessions WHERE agent IN ('claude','codex') AND datetime(updated_at)>=datetime(?,'unixepoch')
            AND length(cwd) BETWEEN 2 AND 2048 AND length(session_id)=36 AND length(file_path)<=4096
            ORDER BY updated_at DESC LIMIT 5000
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return Self() }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        var directories = [String: Int]()
        var refs = [Key: Reference]()
        var conflicts = Set<Key>()
        var logs = [(Key, String)]()
        while !Task.isCancelled {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { return Self() }
            func field(_ i: Int32) -> String {
                guard let bytes = sqlite3_column_text(stmt, i), let value = String(validatingCString: UnsafeRawPointer(bytes).assumingMemoryBound(to: CChar.self)),
                      value.utf8.count == sqlite3_column_bytes(stmt, i) else { return "" }
                return value
            }
            let agent = field(0)
            guard enabled.contains(agent), let id = UUID(uuidString: field(1)) else { continue }
            let key = Key(provider: agent, id: id)
            let cwd = field(2)
            guard cwd.hasPrefix("/"), cwd.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
            let directory = directories[cwd] ?? directories.count
            directories[cwd] = directory
            if let prior = refs[key] {
                if prior.directory != directory { conflicts.insert(key) }
            } else {
                let name = String((cwd as NSString).lastPathComponent.prefix(90))
                refs[key] = Reference(session: refs.count, directory: directory, project: name)
            }
            if agent == "claude" { logs.append((key, field(3))) }
        }
        var index = Self()
        guard !Task.isCancelled else { return index }
        index.available = true
        for (key, ref) in refs where !conflicts.contains(key) {
            if key.provider == "codex" { index.conversations[key.id] = ref }
            else { index.claudeSessions[key.id] = ref }
        }
        // Limit work on every explicit expansion, including for oversized transcripts.
        var remaining = 64 << 20
        var visited = Set<String>()
        for (key, path) in logs.prefix(500) {
            if Task.isCancelled || remaining <= 0 || index.requests.count >= 60_000 { break }
            guard !conflicts.contains(key), let ref = refs[key], path.hasPrefix(claudeRoot.path + "/"),
                  visited.insert(path).inserted else { continue }
            let file = URL(fileURLWithPath: path, isDirectory: false)
            guard file.pathExtension == "jsonl", UUID(uuidString: file.deletingPathExtension().lastPathComponent) == key.id,
                  regular(file) else { continue }
            autoreleasepool {
                index.read(file, id: key.id, ref: ref, remaining: &remaining)
            }
        }
        return index
    }

    private struct Envelope: Decodable {
        let type: String
        let sessionId: UUID
        let requestId: String
    }

    private mutating func read(_ file: URL, id: UUID, ref: Reference, remaining: inout Int) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        let length = Int(min(size, UInt64(min(2 << 20, remaining))))
        remaining -= length
        guard length > 0, (try? handle.seek(toOffset: size - UInt64(length))) != nil,
              let data = try? handle.read(upToCount: length) else { return }
        let decoder = JSONDecoder()
        let marker = Data("\"requestId\"".utf8)
        var first = data.startIndex
        let newline = Data([10])
        while let end = data.range(of: newline, in: first..<data.endIndex)?.lowerBound {
            defer { first = end + 1 }
            if Task.isCancelled || requests.count >= 60_000 { return }
            guard (size == length || first > 0), end - first <= 256 << 10,
                  data.range(of: marker, in: first..<end) != nil,
                  let item = try? decoder.decode(Envelope.self, from: data[first..<end]),
                  item.type == "assistant", item.sessionId == id, (1...256).contains(item.requestId.utf8.count)
            else { continue }
            if let other = requests[item.requestId], other != ref { ambiguous.insert(item.requestId) }
            else { requests[item.requestId] = ref }
        }
    }
}
