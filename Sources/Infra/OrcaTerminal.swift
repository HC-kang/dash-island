import Foundation
import SQLite3

/// Navigation only, initiated by a click. Never start, resume or write to a terminal.
enum OrcaTerminal {
    enum Failure: Error { case unavailable, ambiguous, changed }
    struct Place: Decodable, Equatable {
        let orcaSessionId: UUID
        let kind, agent, hostId, paneKey, worktreeId: String
    }
    private struct Response<T: Decodable>: Decodable { let result: T }
    private struct Location: Decodable {
        let orcaSessionId: UUID
        let kind: String
        let places: [Place]
    }
    private struct Terminals: Decodable {
        struct Row: Decodable {
            let handle, tabId, leafId, worktreeId, executionHostId, agentIdentity: String?
            let connected, orphaned: Bool?
        }
        let truncated: Bool
        let terminals: [Row]
    }
    private struct Confirmation: Decodable {
        struct Focus: Decodable { let navigated: Bool }
        let focus: Focus
    }

    static func identity(provider: String, session: UUID, database: URL) throws -> UUID {
        guard OrcaPreflight.services.contains(provider),
              database.path == database.resolvingSymlinksInPath().path,
              (try? database.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { throw Failure.unavailable }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = handle else {
            if let handle { sqlite3_close(handle) }
            throw Failure.unavailable
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)
        let sql = """
            SELECT orca_session_id,
                   (SELECT count(*) FROM provider_links WHERE orca_session_id=link.orca_session_id COLLATE NOCASE)
            FROM provider_links AS link
            WHERE agent=? AND execution_host='local' AND wsl_distro='' AND provider_session_id=? COLLATE NOCASE
            LIMIT 2
            """
        var statement: OpaquePointer?
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Failure.unavailable }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, provider, -1, transient)
        sqlite3_bind_text(statement, 2, session.uuidString, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_bytes(statement, 0) == 36,
              let bytes = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: bytes))
        else { throw Failure.unavailable }
        // Check both directions independently. Filtering shared targets out
        // before counting the forward candidates could hide a second match.
        guard sqlite3_column_int(statement, 1) == 1, sqlite3_step(statement) == SQLITE_DONE else { throw Failure.ambiguous }
        return id
    }

    static func resolve(provider: String, id: UUID, query: ([String]) throws -> Data) throws -> String {
        let decoder = JSONDecoder()
        func place() throws -> Place {
            let args = ["agent", "show", "orca_session_id:" + id.uuidString.lowercased(), "--environment", "local"]
            let location = try decoder.decode(Response<Location>.self, from: query(args)).result
            guard location.places.count <= 1 else { throw Failure.ambiguous }
            guard location.orcaSessionId == id, location.kind == "terminal",
                  let p = location.places.first, p.orcaSessionId == id, p.kind == "terminal",
                  p.hostId == "local", p.agent == provider, !p.paneKey.isEmpty, !p.worktreeId.isEmpty
            else { throw Failure.unavailable }
            return p
        }
        let initial = try place()
        let data = try query(["terminal", "list", "--environment", "local", "--limit", "500"])
        let list = try decoder.decode(Response<Terminals>.self, from: data).result
        guard !list.truncated else { throw Failure.ambiguous }
        let matches = list.terminals.filter { row in
            guard let tab = row.tabId, let leaf = row.leafId else { return false }
            return row.worktreeId == initial.worktreeId && tab + ":" + leaf == initial.paneKey &&
                row.executionHostId == "local"
        }
        guard matches.count == 1, let target = matches.first,
              target.agentIdentity == provider, target.connected == true, target.orphaned == false,
              let handle = target.handle, handle.hasPrefix("term_"),
              UUID(uuidString: String(handle.dropFirst(5))) != nil,
              try place() == initial else { throw Failure.changed }
        return handle
    }

    static func navigate(provider: String, lookup: () throws -> UUID, query: ([String]) throws -> Data) throws {
        let id = try lookup()
        let handle = try resolve(provider: provider, id: id, query: query)
        guard try lookup() == id else { throw Failure.changed }
        try Task.checkCancellation()
        let response = try query(["terminal", "switch", "--environment", "local", "--terminal", handle])
        guard try JSONDecoder().decode(Response<Confirmation>.self, from: response).result.focus.navigated
        else { throw Failure.changed }
    }

    static func focus(provider: String, session: UUID) async throws {
        let task = Task.detached(priority: .userInitiated) {
            let database = CredentialStore.appSupportURL.deletingLastPathComponent()
                .appendingPathComponent("orca/agent-hooks/agent-identities.db")
            try navigate(provider: provider, lookup: {
                try identity(provider: provider, session: session, database: database)
            }, query: OrcaAccountReader.query)
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
