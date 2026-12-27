import Foundation
import SQLite3

// Fixtures every suite shares: temp folders, vendor logins, the call database,
// preferences of their own and a stub for HTTP. One copy, so a change in a file
// format is a change in one place.

// MARK: - Temp folders

/// A new folder, named the way the app compares paths (`resolvingSymlinksInPath`).
/// Remove it with `removeTempDir`, or let `checkInTempDir` do both.
func makeTempDir(_ tag: String = "tests") throws -> URL {
    let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("dash-island-\(tag)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Also removes a folder the test made read-only.
func removeTempDir(_ dir: URL) {
    try? setMode(0o700, dir)
    try? FileManager.default.removeItem(at: dir)
}

/// `check` with a temp folder of its own.
func checkInTempDir(_ name: String, body: (URL) throws -> Void) -> Int {
    check(name) {
        let dir = try makeTempDir()
        defer { removeTempDir(dir) }
        try body(dir)
    }
}

/// Async twin of `checkInTempDir`.
func checkInTempDirAsync(_ name: String, body: (URL) async throws -> Void) async -> Int {
    await checkAsync(name) {
        let dir = try makeTempDir()
        defer { removeTempDir(dir) }
        try await body(dir)
    }
}

/// Permission bits, e.g. `0o600`.
func fileMode(_ url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

func setMode(_ mode: Int, _ url: URL) throws {
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
}

/// Writes `text`, making the folders above it.
func writeFile(_ text: String, to url: URL) throws {
    try writeFile(Data(text.utf8), to: url)
}

func writeFile(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

/// Preferences of their own, never the app's.
struct TestDefaults {
    let name = "DashIsland.tests.\(UUID().uuidString)"
    let store: UserDefaults

    init() { store = UserDefaults(suiteName: name)! }
    func remove() { store.removePersistentDomain(forName: name) }
}

// MARK: - Accounts and logins

extension Account {
    static func fixture(
        _ label: String = "Fixture",
        vendor: VendorID = "fake",
        id: UUID = UUID(),
        ref: CredentialRef? = nil,
        index: Int = 0,
        createdAt: Date = Date(),
        lastAuthenticatedAt: Date? = nil
    ) -> Account {
        Account(id: id, vendorID: vendor, label: label, credentialRef: ref ?? id.uuidString,
                sortIndex: index, createdAt: createdAt, lastAuthenticatedAt: lastAuthenticatedAt)
    }
}

/// A Codex login in `home`: access `at-old`, refresh `rt-old`.
func writeCodexLogin(in home: URL, lastRefresh: Date? = nil) throws {
    var root: [String: Any] = ["tokens": ["access_token": "at-old", "refresh_token": "rt-old"]]
    if let lastRefresh { root["last_refresh"] = ISO8601DateFormatter().string(from: lastRefresh) }
    try writeFile(JSONSerialization.data(withJSONObject: root), to: home.appendingPathComponent("auth.json"))
}

/// A Grok login in `home`: access `at-old`, refresh `rt-old`, long expired by default.
func writeGrokLogin(in home: URL, expiresAt: String = "2020-01-01T00:00:00Z") throws {
    try writeFile(
        #"{"https://auth.x.ai::client-1":{"key":"at-old","refresh_token":"rt-old","expires_at":"\#(expiresAt)"}}"#,
        to: home.appendingPathComponent("auth.json")
    )
}

/// A Claude login in `dir` whose access token is already expired: access
/// `at-old`, refresh `rt-old`.
func writeClaudeLogin(in dir: URL) throws {
    let expired = Int(Date().addingTimeInterval(-60).timeIntervalSince1970 * 1000)
    try writeFile(
        #"{"claudeAiOauth":{"accessToken":"at-old","refreshToken":"rt-old","expiresAt":\#(expired),"subscriptionType":"pro"}}"#,
        to: dir.appendingPathComponent(".credentials.json")
    )
}

/// Ties `account` to a collector identity, the way the app stores it under `root`.
@discardableResult
func writeUsageMatch(_ account: Account, identity: String, root: URL) throws -> URL {
    let file = root.appendingPathComponent("accounts/\(account.credentialRef)/usage-match")
    try writeFile(DashboardActivity.match(account, identity), to: file)
    return file
}

extension QuotaHistory {
    /// Every window rose one point per five minutes up to its current reading.
    /// `steps` counts readings back from `now`.
    static func rising(_ windows: [StatusExport.Window], to now: Date, steps: [Int] = [2, 1, 0]) -> QuotaHistory {
        var log = QuotaHistory()
        for window in windows {
            log.samples[window.label] = steps.map { step in
                .init(at: now.addingTimeInterval(-300 * Double(step)),
                      used: Double(window.usedPercent - step) / 100, resetAt: window.resetAt)
            }
        }
        return log
    }
}

// MARK: - SQLite

/// A database file for a reader under test. It closes with its last use;
/// `close()` is for a test that needs the write-ahead log kept until then.
final class TestDatabase {
    private var handle: OpaquePointer?

    init(_ url: URL) throws { try assertEqual(sqlite3_open(url.path, &handle), SQLITE_OK) }
    deinit { close() }

    func run(_ sql: String) throws { try assertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK) }
    func close() {
        sqlite3_close(handle)
        handle = nil
    }

    /// The collector's database in `directory`, with its table of calls. The file
    /// name and the columns are spelled out: they are the contract with
    /// `scripts/usage-collector.py` and `collector/src/main.rs`, not the app's choice.
    static func calls(in directory: URL) throws -> TestDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let db = try TestDatabase(directory.appendingPathComponent("account-usage.sqlite"))
        try db.run("""
            CREATE TABLE usage_events(
                provider TEXT NOT NULL, identity TEXT NOT NULL, event_id TEXT NOT NULL,
                timestamp REAL NOT NULL, model TEXT NOT NULL,
                input INTEGER NOT NULL, output INTEGER NOT NULL,
                cache_write INTEGER NOT NULL, cache_read INTEGER NOT NULL, dollars REAL,
                PRIMARY KEY(provider, identity, event_id));
            """)
        return db
    }

    /// The table that ties Claude calls to a session, added in collector version 4.
    func addSessions() throws {
        try run("""
            CREATE TABLE claude_sessions(
                identity TEXT NOT NULL, event_id TEXT NOT NULL, digest BLOB NOT NULL,
                PRIMARY KEY(identity, event_id)) WITHOUT ROWID;
            """)
    }
}

// MARK: - HTTP

/// Answers every `URLSession.shared` request in-process; tests never reach a vendor.
final class StubHTTP: URLProtocol {
    typealias Answer = (status: Int, body: String, headers: [String: String])

    nonisolated(unsafe) static var route: ((URLRequest) -> Answer)?
    /// URLs answered since the last `with` began, in order.
    nonisolated(unsafe) static var requestURLs: [URL] = []
    static var requestCount: Int { requestURLs.count }

    static func with<T>(
        status: Int,
        body: String,
        headers: [String: String] = [:],
        _ run: () async -> T
    ) async -> T {
        await with(route: { _ in (status, body, headers) }, run)
    }

    /// One answer per request, e.g. by host or by `Authorization` header.
    static func with<T>(route: @escaping (URLRequest) -> Answer, _ run: () async -> T) async -> T {
        self.route = route
        requestURLs = []
        URLProtocol.registerClass(StubHTTP.self)
        defer {
            URLProtocol.unregisterClass(StubHTTP.self)
            self.route = nil
        }
        return await run()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url { Self.requestURLs.append(url) }
        guard let stub = Self.route?(request), let url = request.url,
              let http = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
