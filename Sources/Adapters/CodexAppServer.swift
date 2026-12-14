import Foundation

/// Preview uses only Codex's own isolated login and read methods. Never call
/// legacy usage/refresh endpoints as a fallback when identity is unavailable.
struct CodexAppServer: VendorAdapter {
    let id = "codex"
    let displayName = "Codex"
    let minPollSeconds = 120
    static let mismatch = "Account identity mismatch"

    func beginAdd() async throws -> AddAccountResult {
        let result = try await CodexAdapter().beginAdd()
        let dir = CredentialStore.directoryURL(for: result.credentialRef)
        do {
            guard let identity = Self.localID(dir) else { throw Failure.identity }
            try Data(identity.utf8).write(to: Self.binding(dir), options: .atomic)
            return result
        } catch {
            try? CredentialStore.removeDirectory(for: result.credentialRef)
            throw error
        }
    }

    func reauthenticate(_ ref: CredentialRef) async throws -> CredentialRef {
        let dir = CredentialStore.directoryURL(for: ref)
        guard let identity = Self.boundID(dir) else { throw Failure.identity }
        return try await CodexAdapter().signInAgain(ref, expectedIdentity: identity)
    }

    static func localID(_ dir: URL) -> String? {
        AccountUsageReader.identity(provider: "codex", home: dir)
    }

    static func binding(_ dir: URL) -> URL { dir.appendingPathComponent(".island-identity") }

    static func boundID(_ dir: URL) -> String? {
        try? String(contentsOf: binding(dir), encoding: .utf8)
    }

    /// A crash may leave a different login beside the original .prior file.
    /// Restore the original unless a matching live login already landed.
    static func recoverLogin(in home: URL) {
        guard let expected = boundID(home) else { return }
        let paths = CodexAdapter.authFiles(codexHome: home)
        let moved = paths.filter { FileManager.default.fileExists(atPath: CredentialStore.PriorFiles.priorURL(for: $0).path) }
        guard !moved.isEmpty else { return }
        let original = CredentialStore.PriorFiles(paths: paths, moved: moved)
        if localID(home) == expected { original.discard() } else { original.restore() }
    }

    enum Failure: Error, LocalizedError {
        case identity, invalid, unavailable, limited, login
        var errorDescription: String? {
            switch self {
            case .identity: String(localized: "Account identity could not be verified.")
            case .invalid: String(localized: "Invalid usage response")
            case .unavailable: String(localized: "Codex CLI unavailable")
            case .limited: String(localized: "rate limited")
            case .login: String(localized: "needs sign-in")
            }
        }
    }

    func fetchUsage(_ ref: CredentialRef) async -> UsageSnapshot {
        let dir = CredentialStore.directoryURL(for: ref)
        func failed(_ cause: UsageError) -> UsageSnapshot {
            UsageSnapshot(primary: .init(usedFraction: 0), secondary: nil, plan: nil,
                          fetchedAt: Date(), error: cause)
        }
        guard let expected = Self.boundID(dir) else { return failed(.parse(Self.mismatch)) }
        guard let current = Self.localID(dir) else { return failed(.authRequired) }
        guard current == expected else { return failed(.parse(Self.mismatch)) }
        do {
            guard let path = CodexAdapter.locateCodexBinary() else { throw Failure.unavailable }
            let data = try await Self.read(binary: path, home: dir)
            guard Self.localID(dir) == expected else { throw Failure.identity }
            return try Self.parse(data, expected: expected)
        } catch Failure.identity { return failed(.parse(Self.mismatch)) }
        catch Failure.login { return failed(.authRequired) }
        catch Failure.limited { return failed(.rateLimited(retryAfter: nil)) }
        catch Failure.unavailable { return failed(.network(Failure.unavailable.localizedDescription)) }
        catch { return failed(.parse(Failure.invalid.localizedDescription)) }
    }

    struct Reading: Decodable {
        let accountId: String?
        let rateLimits: Bucket
        let rateLimitsByLimitId: [String: Bucket]?
        let ordinaryUsageAllowed: Bool?
        struct Bucket: Decodable {
            let limitId: String?
            let primary, secondary: Window?
            let planType: String?
            let spendControlReached: Bool?
            let rateLimitReachedType: String?
            var blocked: Bool { spendControlReached == true || rateLimitReachedType != nil }
        }
        struct Window: Decodable {
            let usedPercent: Double
            let windowDurationMins: Int?
            let resetsAt: Double?
            func usage(label: String? = nil) throws -> WindowUsage {
                guard (0...100).contains(usedPercent),
                      resetsAt.map({ (0...253402300799).contains($0) }) ?? true
                else { throw Failure.invalid }
                let kind: UsageWindowKind
                switch windowDurationMins {
                case 300: kind = .fiveHour
                case 10080: kind = .weekly
                default: kind = .unknown
                }
                return .init(usedFraction: usedPercent / 100,
                             resetAt: resetsAt.map(Date.init(timeIntervalSince1970:)),
                             kind: kind, labelOverride: label)
            }
        }
    }

    static func parse(_ data: Data, expected: String) throws -> UsageSnapshot {
        let result = try JSONDecoder().decode(Reading.self, from: data)
        guard let id = result.accountId,
              AccountUsageReader.identity(provider: "codex", account: id) == expected
        else { throw Failure.identity }
        let bucket = result.rateLimitsByLimitId?["codex"] ?? result.rateLimits
        guard bucket.limitId == nil || bucket.limitId == "codex" else { throw Failure.invalid }
        let own = try [bucket.primary, bucket.secondary].compactMap { try $0?.usage() }
        guard let first = own.first, Set(own.map(\.kind)).count == own.count else { throw Failure.invalid }
        var scoped: [WindowUsage] = []
        for (key, other) in (result.rateLimitsByLimitId ?? [:]).sorted(by: { $0.key < $1.key }) where key != "codex" {
            guard other.limitId == nil || other.limitId == key else { throw Failure.invalid }
            for window in [other.primary, other.secondary].compactMap({ $0 }) {
                var value = try window.usage()
                value.accessBlocked = other.blocked
                value.modelScope = key
                value.labelOverride = "\(key) \(value.kind.shortLabel)"
                scoped.append(value)
            }
        }
        var snapshot = UsageSnapshot(primary: first, secondary: own.dropFirst().first,
                                     tertiary: scoped.first, extras: Array(scoped.dropFirst()),
                                     plan: bucket.planType, fetchedAt: Date(), error: nil)
        snapshot.ordinaryUsageAllowed = (bucket.blocked || result.rateLimits.blocked) ? false : result.ordinaryUsageAllowed
        if bucket.primary != nil, bucket.secondary == nil, first.kind == .weekly, snapshot.ordinaryUsageAllowed == true {
            snapshot.codexWeeklyOnly = true
        }
        return snapshot
    }

    static func environment(home: URL) -> [String: String] {
        ["CODEX_HOME": home.path, "HOME": home.path,
         "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "LANG": "en_US.UTF-8"]
    }

    /// One bounded stdio exchange per scheduled reading. No daemon, server
    /// sockets, threads, model calls or inherited API keys.
    static func read(binary: String, home: URL, timeout: Duration = .seconds(10)) async throws -> Data {
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: binary)
        child.arguments = ["app-server", "--stdio"]
        child.environment = environment(home: home)
        child.currentDirectoryURL = home
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        do { try child.run() } catch { throw Failure.unavailable }
        let timer = Task {
            try await Task.sleep(for: timeout)
            LoginProcess.terminate(child)
        }
        defer {
            timer.cancel()
            try? input.fileHandleForWriting.close()
            LoginProcess.terminate(child)
        }
        return try await LoginProcess.supervise(child) {
            func send(_ line: String) throws {
                try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
            }
            try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"dash_island","version":"1"},"capabilities":null}}"#)
            var waiting = 1
            for try await line in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard line.utf8.count <= 1_048_576,
                      let frame = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                else { throw Failure.invalid }
                guard frame["id"] as? Int == waiting, frame["method"] == nil else { continue }
                if let error = frame["error"] as? [String: Any] {
                    switch error["code"] as? Int {
                    case 401: throw Failure.login
                    case 429: throw Failure.limited
                    default: throw Failure.unavailable
                    }
                }
                guard let body = frame["result"] as? [String: Any] else { throw Failure.invalid }
                switch waiting {
                case 1:
                    try send(#"{"method":"initialized","params":{}}"#)
                    try send(#"{"id":2,"method":"account/read","params":{"refreshToken":false}}"#)
                case 2:
                    guard let account = body["account"] as? [String: Any],
                          account["type"] as? String == "chatgpt" else { throw Failure.login }
                    try send(#"{"id":3,"method":"account/rateLimits/read","params":null}"#)
                default: return try JSONSerialization.data(withJSONObject: body)
                }
                waiting += 1
            }
            throw Failure.unavailable
        }
    }
}
