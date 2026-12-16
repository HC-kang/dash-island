import Foundation
import SQLite3
import CryptoKit

/// Ephemeral join keys only. The dashboard never needs Orca titles or message text.
final class OrcaSessionIndex {
    typealias Reference = SessionUsage.Reference
    private var conversations = [UUID: Reference]()
    private var claudeSessions = [Data: Reference]()
    private struct LogCandidate {
        let id: UUID
        let path: String
        let ref: Reference
        let created, updated: Date?
    }
    private var pendingLogs = [LogCandidate]()
    private(set) var checkedLogs = false

    static func sessionDigest(_ id: UUID) -> Data {
        Data(SHA256.hash(data: Data(("claude-session-v1:" + id.uuidString.lowercased()).utf8)))
    }

    private var requests = [String: Reference]()
    private var ambiguous = Set<String>()
    private(set) var available = false

    enum SessionKey: Hashable {
        case codex(UUID)
        case claude(Data)
    }

    /// Direct collector evidence only. Never fall back to searching logs.
    static func directSession(_ provider: String, event: String, digest: Data?) -> SessionKey? {
        if provider == "claude", let digest {
            return digest.count == 32 && digest.contains(where: { $0 != 0 }) ? .claude(digest) : nil
        }
        guard let split = event.firstIndex(of: ":"),
              let id = UUID(uuidString: String(event[..<split])),
              id.uuidString != "00000000-0000-0000-0000-000000000000" else { return nil }
        let stamp = event[event.index(after: split)...]
        if provider == "claude" { return UInt64(stamp) == nil ? nil : .claude(sessionDigest(id)) }
        guard provider == "codex", (Int64(stamp) ?? 0) > 0 ||
                (try? Date.ISO8601FormatStyle(includingFractionalSeconds: stamp.contains(".")).parse(String(stamp))) != nil
        else { return nil }
        return .codex(id)
    }

    func resolve(_ provider: String, event: String, digest: Data? = nil, allowLogs: Bool = true) -> Reference? {
        match(provider, event: event, digest: digest, allowLogs: allowLogs).ref
    }

    func match(_ provider: String, event: String, digest: Data?, allowLogs: Bool,
               legacyRange: ClosedRange<Date>? = nil) -> (ref: Reference?, origin: SessionCoverage.Origin) {
        switch Self.directSession(provider, event: event, digest: digest) {
        case .codex(let id): return (conversations[id], .session)
        case .claude(let key): return (claudeSessions[key], .session)
        case nil:
            if digest != nil { return (nil, .conflict) }
            guard provider == "claude", !event.isEmpty else { return (nil, .missing) }
            guard allowLogs else { return (nil, .request) }
            if !checkedLogs { readLegacyLogs(range: legacyRange) }
            return ambiguous.contains(event) ? (nil, .conflict) : (requests[event], .request)
        }
    }

    private struct Key: Hashable { let provider: String; let id: UUID }
    private static func regular(_ file: URL) -> Bool {
        file.path == file.standardizedFileURL.path &&
            file.path == file.resolvingSymlinksInPath().path &&
            (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    static func load(database: URL, claudeRoot: URL, since: Date, enabled: Set<String>, includeLogs: Bool = true) -> Self {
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
        let hasCreated = includeLogs && sqlite3_table_column_metadata(db, "main", "sessions", "created_at", nil, nil, nil, nil, nil) == SQLITE_OK
        let sql = """
            SELECT agent, session_id, cwd, CASE WHEN agent='claude' THEN file_path END,
                   strftime('%s', \(hasCreated ? "created_at" : "NULL")), strftime('%s', updated_at)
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
        var logs = [(Key, String, Date?, Date?)]()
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
                refs[key] = Reference(session: refs.count, directory: directory, project: name, providerSession: id)
            }
            if includeLogs && agent == "claude" {
                func date(_ i: Int32) -> Date? {
                    sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, i))
                }
                logs.append((key, field(3), date(4), date(5)))
            }
        }
        let index = Self()
        guard !Task.isCancelled else { return index }
        index.available = true
        for (key, ref) in refs where !conflicts.contains(key) {
            if key.provider == "codex" { index.conversations[key.id] = ref }
            else { index.claudeSessions[sessionDigest(key.id)] = ref }
        }
        for (key, path, created, updated) in logs {
            guard !conflicts.contains(key), let ref = refs[key], path.hasPrefix(claudeRoot.path + "/") else { continue }
            index.pendingLogs.append(LogCandidate(id: key.id, path: path, ref: ref, created: created, updated: updated))
        }
        return index
    }

    // Delay all transcript I/O until a verified Claude call needs the
    // legacy path. Do this at most once per snapshot, even for mixed data.
    private func readLegacyLogs(range: ClosedRange<Date>?) {
        checkedLogs = true
        defer { pendingLogs.removeAll() }
        var remaining = 64 << 20
        var visited = Set<String>()
        // The first request-only call is the newest one in the selected
        // interval. Do not spend the byte budget on later, directly linked
        // sessions. Timestamps never establish ownership or a match.
        var candidates = 0
        for log in pendingLogs {
            if let range {
                if let start = log.created, start.timeIntervalSince(range.upperBound) > 300 { continue }
                if let end = log.updated, range.lowerBound.timeIntervalSince(end) > 300 { continue }
            }
            if candidates == 500 { break }
            candidates += 1
            let (id, path, ref) = (log.id, log.path, log.ref)
            if Task.isCancelled || remaining <= 0 || requests.count >= 60_000 { break }
            guard visited.insert(path).inserted else { continue }
            let file = URL(fileURLWithPath: path, isDirectory: false)
            guard file.pathExtension == "jsonl", UUID(uuidString: file.deletingPathExtension().lastPathComponent) == id,
                  Self.regular(file) else { continue }
            autoreleasepool {
                read(file, id: id, ref: ref, remaining: &remaining)
            }
        }
    }

    private struct Envelope: Decodable {
        let type: String
        let sessionId: UUID
        let requestId: String
    }

    private func read(_ file: URL, id: UUID, ref: Reference, remaining: inout Int) {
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
