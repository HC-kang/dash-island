import Foundation
import CryptoKit
import SQLite3

/// Joins completed-call telemetry to provider identity, never to a current global login.
enum AccountUsageReader {
    static var directory: URL { CredentialStore.appSupportURL.appendingPathComponent("tracking") }

    /// Running collector vs the copy bundled with this app build.
    static func collectorHealth(now: Date = Date()) -> CollectorHealth {
        let status = (try? Data(contentsOf: directory.appendingPathComponent("collector-status.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let bundled = Bundle.main.url(forResource: "usage-collector", withExtension: "py")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .flatMap(CollectorHealth.version(inScript:))
        return CollectorHealth.assess(status: status, bundledVersion: bundled, now: now)
    }

    static func identity(provider: String, account: String, organization: String = "") -> String? {
        guard !account.isEmpty, account.count <= 512, organization.count <= 512 else { return nil }
        let value = provider + "\0" + account.lowercased() + "\0" + organization.lowercased()
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func identity(provider: String, home: URL) -> String? {
        if provider == "codex", let id = CodexAdapter.readCredentials(codexHome: home)?.accountID {
            return identity(provider: provider, account: id)
        }
        if provider == "claude",
           let data = try? Data(contentsOf: home.appendingPathComponent(".claude.json")),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let oauth = root["oauthAccount"] as? [String: Any],
           let account = oauth["accountUuid"] as? String,
           let organization = oauth["organizationUuid"] as? String {
            return identity(provider: provider, account: account, organization: organization)
        }
        return nil
    }

    static func read(provider: String, identity: String?, directory: URL = directory,
                     now: Date = Date()) -> LocalUsageArchive.Snapshot {
        guard let identity else {
            return .init(events: [], notice: String(localized: "Account identity unavailable. Sign in again to this account to reconnect tracking."))
        }
        let result = readAccounts(provider: provider, directory: directory, now: now)
        return .init(events: result.accounts[identity] ?? [], notice: result.notice)
    }

    /// Recent completed calls, including models with no dollar price. Read only the
    /// last three minutes using the collector's provider/time index. Keep identities
    /// in memory and use the same token weighting as the managed Claude log reader.
    struct Activity: Equatable, Sendable {
        let lastCall: Date
        let ratio: Double
        func isRecent(at now: Date) -> Bool { (0..<180).contains(now.timeIntervalSince(lastCall)) }
    }

    static func recentActivity(directory: URL = directory, now: Date, since: Date = .distantPast) -> [String: Activity] {
        let file = directory.appendingPathComponent("account-usage.sqlite")
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = pointer else {
            if let pointer { sqlite3_close(pointer) }
            return [:]
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)
        let sql = """
        SELECT identity, MAX(timestamp), TOTAL(input + output + cache_write + cache_read * 0.05)
          FROM usage_events
         WHERE provider IN ('codex', 'claude') AND timestamp > ? AND timestamp <= ? AND timestamp >= ?
           AND input >= 0 AND output >= 0 AND cache_write >= 0 AND cache_read >= 0
           AND (input > 0 OR output > 0 OR cache_write > 0 OR cache_read > 0)
         GROUP BY identity
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [:] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, now.timeIntervalSince1970 - 180)
        sqlite3_bind_double(statement, 2, now.timeIntervalSince1970)
        sqlite3_bind_double(statement, 3, since.timeIntervalSince1970)
        var result: [String: Activity] = [:]
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { return result }
            guard rc == SQLITE_ROW, let id = sqlite3_column_text(statement, 0) else { return [:] }
            let key = String(cString: id)
            let tokens = sqlite3_column_double(statement, 2)
            guard !key.isEmpty, tokens.isFinite, tokens > 0 else { continue }
            result[key] = Activity(lastCall: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                                   ratio: min(2, tokens / 25_000))
        }
    }

    /// Captured spend for one identity in a half-open range, or nil when the
    /// database is missing or unreadable. Kept as a single indexed query because the
    /// between-poll projection calls it on every scheduler tick — never reuse the
    /// 30-day event read for that.
    ///
    /// The collector prices Claude rows itself but stores Codex rows without a price.
    /// Those are priced here from `catalog` by model, the same way the detail panel
    /// prices them. A row whose model has no catalog price is skipped, never guessed,
    /// so a missing price only makes the projection lag.
    static func capturedDollars(
        provider: String,
        identity: String,
        from: Date,
        to: Date,
        directory: URL = directory,
        catalog: @autoclosure () -> UsagePriceCatalog? = prices
    ) -> Double? {
        guard to > from else { return 0 }
        let file = directory.appendingPathComponent("account-usage.sqlite")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = pointer else {
            if let pointer { sqlite3_close(pointer) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        var statement: OpaquePointer?
        let sql = """
        SELECT model, SUM(dollars),
               SUM(CASE WHEN dollars IS NULL THEN input END), SUM(CASE WHEN dollars IS NULL THEN output END),
               SUM(CASE WHEN dollars IS NULL THEN cache_write END), SUM(CASE WHEN dollars IS NULL THEN cache_read END)
        FROM usage_events
        WHERE provider=? AND identity=? AND timestamp>? AND timestamp<=?
        GROUP BY model
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, provider, -1, transient)
        sqlite3_bind_text(statement, 2, identity, -1, transient)
        sqlite3_bind_double(statement, 3, from.timeIntervalSince1970)
        sqlite3_bind_double(statement, 4, to.timeIntervalSince1970)
        var total = 0.0
        var rates: UsagePriceCatalog?
        var ratesLoaded = false
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { return nil }
            if sqlite3_column_type(statement, 1) != SQLITE_NULL {
                total += sqlite3_column_double(statement, 1)
            }
            guard sqlite3_column_type(statement, 2) != SQLITE_NULL, let model = sqlite3_column_text(statement, 0) else { continue }
            let tokens = UsageTokens(input: sqlite3_column_int64(statement, 2), output: sqlite3_column_int64(statement, 3),
                                     cacheWrite: sqlite3_column_int64(statement, 4), cacheRead: sqlite3_column_int64(statement, 5))
            if !ratesLoaded { rates = catalog(); ratesLoaded = true }
            if tokens.valid, let price = rates?.price(for: String(cString: model), at: to) {
                total += price.estimate(tokens)
            }
        }
        guard total.isFinite, total >= 0 else { return nil }
        return total
    }

    /// Prices for rows stored without one: the downloaded catalog, else the bundled copy.
    /// Loaded once; the projection needs prices that stay consistent, not the newest.
    static let prices: UsagePriceCatalog? = loadPrices()

    static var priceCacheURL: URL { CredentialStore.appSupportURL.appendingPathComponent("usage-prices.json") }

    static func loadPrices(from files: [URL] = [priceCacheURL,
        Bundle.main.url(forResource: "usage-prices", withExtension: "json")].compactMap { $0 }) -> UsagePriceCatalog? {
        for file in files {
            if let data = try? Data(contentsOf: file),
               let value = try? JSONDecoder().decode(UsagePriceCatalog.self, from: data), value.valid {
                return value
            }
        }
        return nil
    }

    // Read all identities in one SQLite snapshot so account and total views agree.
    static func readAccounts(provider: String, directory: URL = directory,
                             now: Date = Date()) -> (accounts: [String: [LocalUsageEvent]], notice: String?) {
        let start = Calendar.current.date(byAdding: .day, value: -30, to: Calendar.current.startOfDay(for: now))!
        var accounts: [String: [LocalUsageEvent]] = [:]
        let notice = scan(provider: provider, directory: directory, start: start, now: now, includeID: true) { key, event in
            accounts[key, default: []].append(event)
        }
        return (accounts, notice)
    }

    /// The notch detail only uses local-hour totals and the last call time.
    /// Keep reported and inferred prices separate. Preserve local calendar
    /// boundaries (including DST) and the pricing catalog's UTC day boundary.
    static func hourlyAccounts(provider: String, directory: URL = directory, now: Date = Date(),
                               calendar: Calendar = .current) -> (accounts: [String: [LocalUsageEvent]], notice: String?) {
        struct Bucket: Hashable {
            let identity: String
            let model: String
            let hour: Date
            let utcDay: Int
            let priced: Bool
        }
        let start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now))!
        var bins = [Bucket: LocalUsageEvent]()
        var accounts = [String: [LocalUsageEvent]]()
        var span: DateInterval?
        let notice = scan(provider: provider, directory: directory, start: start, now: now) { identity, event in
            if span == nil || event.date < span!.start || event.date >= span!.end {
                span = calendar.dateInterval(of: .hour, for: event.date)
            }
            let key = Bucket(identity: identity, model: event.model, hour: span?.start ?? event.date,
                             utcDay: Int(event.date.timeIntervalSince1970 / 86400), priced: event.reportedDollars != nil)
            guard var prior = bins[key] else { bins[key] = event; return }
            let sum = prior.tokens + event.tokens
            guard sum.valid else {
                accounts[identity, default: []].append(prior)
                bins[key] = event
                return
            }
            prior.tokens = sum
            prior.date = max(prior.date, event.date)
            if let cost = event.reportedDollars { prior.reportedDollars = (prior.reportedDollars ?? 0) + cost }
            bins[key] = prior
        }
        for (key, event) in bins { accounts[key.identity, default: []].append(event) }
        return (accounts, notice)
    }

    /// One read-only SQLite snapshot, bounded by the requested interval.
    /// Do not materialize the provider's event history for a chart.
    static func scan(provider: String, directory: URL, start: Date, now: Date, includeID: Bool = false,
                     visit: (String, LocalUsageEvent) -> Void) -> String? {
        scan(provider: provider, directory: directory, start: start, now: now, includeID: includeID,
             includeSessions: false) { key, event, _ in visit(key, event) }
    }

    static func scan(provider: String, directory: URL, start: Date, now: Date, includeID: Bool,
                     includeSessions: Bool, visit: (String, LocalUsageEvent, Data?) -> Void) -> String? {
        scanWithOwnerCheck(provider: provider, directory: directory, start: start, now: now,
                           includeID: includeID, includeSessions: includeSessions, newestFirst: false) { key, event, digest, _ in
            visit(key, event, digest)
        }
    }

    /// Request IDs predate direct session links. Only verify IDs that matched
    /// a project. Check every stored login, including those outside the group
    /// and the chart interval, against the same read-only SQLite snapshot.
    static func scanWithOwnerCheck(provider: String, directory: URL, start: Date, now: Date, includeID: Bool,
                                   includeSessions: Bool, newestFirst: Bool,
                                   visit: (String, LocalUsageEvent, Data?, () -> Bool) -> Void) -> String? {
        let file = directory.appendingPathComponent("account-usage.sqlite")
        guard FileManager.default.fileExists(atPath: file.path) else {
            return String(localized: "Account tracking is not connected yet.")
        }
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = pointer else {
            if let pointer { sqlite3_close(pointer) }
            return String(localized: "Account history could not be read. Try again shortly.")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        var statement: OpaquePointer?
        // Optional v4 metadata. Keep older databases and routine chart reads
        // on the original query. A scalar lookup cannot multiply event rows.
        let links = includeSessions && provider == "claude" &&
            sqlite3_table_column_metadata(db, "main", "claude_sessions", "digest", nil, nil, nil, nil, nil) == SQLITE_OK
        let column = links ? """
            ,(SELECT digest FROM claude_sessions AS s WHERE s.identity=e.identity AND s.event_id=e.event_id)
            """ : ""
        let sql = """
        SELECT event_id,timestamp,model,input,output,cache_write,cache_read,dollars,identity\(column)
        FROM usage_events AS e WHERE provider=? AND timestamp>=? AND timestamp<=?
        \(newestFirst ? "ORDER BY timestamp DESC" : "")
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return String(localized: "Account history format could not be read.")
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, provider, -1, transient)
        sqlite3_bind_double(statement, 2, start.timeIntervalSince1970)
        sqlite3_bind_double(statement, 3, now.timeIntervalSince1970)
        var ownerCheck: OpaquePointer?
        var prepared = false
        defer { if let ownerCheck { sqlite3_finalize(ownerCheck) } }
        func uniqueOwner() -> Bool {
            guard provider == "claude", sqlite3_column_type(statement, 0) == SQLITE_TEXT,
                  let event = sqlite3_column_text(statement, 0),
                  sqlite3_column_bytes(statement, 0) == strlen(event) else { return false }
            if !prepared {
                prepared = true
                ownerCheck = prepareOwnerCheck(db)
            }
            guard let ownerCheck else { return false }
            sqlite3_reset(ownerCheck)
            guard sqlite3_bind_text(ownerCheck, 1, event, -1, transient) == SQLITE_OK,
                  sqlite3_step(ownerCheck) == SQLITE_ROW else { return false }
            return sqlite3_column_int(ownerCheck, 0) == 1
        }
        while !Task.isCancelled {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW, let id = sqlite3_column_text(statement, 0), let model = sqlite3_column_text(statement, 2),
                  let identity = sqlite3_column_text(statement, 8) else {
                return String(localized: "Some account records could not be read.")
            }
            let tokens = UsageTokens(input: sqlite3_column_int64(statement, 3), output: sqlite3_column_int64(statement, 4),
                                     cacheWrite: sqlite3_column_int64(statement, 5), cacheRead: sqlite3_column_int64(statement, 6))
            guard tokens.valid else { continue }
            // NULL means a legacy/missing link. An empty or invalid blob is
            // an explicit veto and must not fall back to a transcript match.
            var digest: Data?
            if links, sqlite3_column_type(statement, 9) != SQLITE_NULL {
                if sqlite3_column_type(statement, 9) == SQLITE_BLOB, sqlite3_column_bytes(statement, 9) == 32,
                   let bytes = sqlite3_column_blob(statement, 9) {
                    digest = Data(bytes: bytes, count: 32)
                } else { digest = Data() }
            }
            visit(String(cString: identity), LocalUsageEvent(id: includeID ? String(cString: id) : "", date: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                model: String(cString: model), tokens: tokens,
                reportedDollars: sqlite3_column_type(statement, 7) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 7)), digest, uniqueOwner)
        }
        return String(localized: "Some account records could not be read.")
    }

    // Bind the distinct owners once so each check can use the existing
    // (provider, identity, event_id) primary key instead of a history scan.
    private static func prepareOwnerCheck(_ db: OpaquePointer) -> OpaquePointer? {
        var cursor: OpaquePointer?
        let identities = "SELECT DISTINCT identity FROM usage_events WHERE provider='claude' LIMIT 129"
        guard sqlite3_prepare_v2(db, identities, -1, &cursor, nil) == SQLITE_OK, let cursor else { return nil }
        defer { sqlite3_finalize(cursor) }
        var owners = [String]()
        while !Task.isCancelled {
            let rc = sqlite3_step(cursor)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW, owners.count < 128, sqlite3_column_type(cursor, 0) == SQLITE_TEXT,
                  (1...512).contains(sqlite3_column_bytes(cursor, 0)), let bytes = sqlite3_column_text(cursor, 0),
                  let identity = String(validatingCString: UnsafeRawPointer(bytes).assumingMemoryBound(to: CChar.self)),
                  identity.utf8.count == sqlite3_column_bytes(cursor, 0) else { return nil }
            owners.append(identity)
        }
        guard !Task.isCancelled, !owners.isEmpty else { return nil }
        let slots = (2...(owners.count + 1)).map { "?\($0)" }.joined(separator: ",")
        let query = "SELECT count(*) FROM usage_events WHERE provider='claude' AND identity IN (\(slots)) AND event_id=?1"
        var check: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &check, nil) == SQLITE_OK, let check else { return nil }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, owner) in owners.enumerated() {
            guard sqlite3_bind_text(check, Int32(i + 2), owner, -1, transient) == SQLITE_OK else {
                sqlite3_finalize(check)
                return nil
            }
        }
        return check
    }
}
