import Foundation
import CryptoKit

extension DashboardActivity {
    // Only the producer resolves provider credentials. A private, account- and
    // login-specific digest lets the read-only dashboard match telemetry keys.
    static func match(_ account: Account, _ identity: String) -> Data {
        let epoch = Int64((account.lastAuthenticatedAt ?? account.createdAt).timeIntervalSince1970)
        return Data(SHA256.hash(data: Data("\(account.id)/\(account.vendorID)/\(epoch)/\(identity)".utf8)))
    }

    // During reauthentication an old digest can still be on disk. It is not
    // evidence that the new login had no calls.
    static func currentMatch(_ url: URL, for account: Account) -> Data? {
        guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              modified >= (account.lastAuthenticatedAt ?? account.createdAt),
              let digest = try? Data(contentsOf: url), digest.count == 32 else { return nil }
        return digest
    }

    static func publishMatch(account: Account, identity: String) {
        guard UUID(uuidString: account.credentialRef) != nil else { return }
        let home = CredentialStore.directoryURL(for: account.credentialRef)
        let url = home.appendingPathComponent("usage-match")
        guard url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL else { return }
        let key = match(account, identity)
        guard currentMatch(url, for: account) != key else { return }
        do {
            try key.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { Log.local.warn("Unable to update local usage match") }
    }

    static func load(account: Account, root: URL, now: Date, range: ChartRange) async -> Self? {
        await load(accounts: ["single": account], root: root, now: now, range: range)["single"]
    }

    /// Read each provider once per selection. Duplicate registrations of the same
    /// login share a stream. Its earliest valid login includes the full union.
    static func load(accounts: [String: Account], root: URL, now: Date, range: ChartRange) async -> [String: Self] {
        await loadDetail(accounts: accounts, root: root, now: now, range: range, includeSessions: false).0
    }

    static func recentWork(accounts: [String: Account], root: URL, now: Date) async -> RecentWork? {
        let supported = accounts.filter { OrcaPreflight.services.contains($0.value.vendorID) }
        guard !supported.isEmpty else { return nil }
        let (readings, report) = await read(accounts: supported, root: root, now: now, range: .hour,
                                            includeSessions: true, recentOnly: true)
        guard var report, !report.entries.isEmpty else { return nil }
        let incomplete = supported.compactMap { key, account -> String? in
            let start = account.lastAuthenticatedAt ?? account.createdAt
            guard let reading = readings[key], reading.notice == nil,
                  RecentWork.hasBothWindows(since: start, now: now) else { return key }
            return nil
        }
        report.inputs.finish(end: now, incomplete: Set(incomplete))
        return RecentWork(at: now, report: report, incomplete: Set(incomplete))
    }

    static func loadDetail(accounts: [String: Account], root: URL, now: Date, range: ChartRange,
                           includeSessions: Bool, interval: Int? = nil) async -> ([String: Self], SessionUsage?) {
        await read(accounts: accounts, root: root, now: now, range: range, includeSessions: includeSessions,
                   recentOnly: false, interval: interval)
    }

    private static func read(accounts: [String: Account], root: URL, now: Date, range: ChartRange,
                             includeSessions: Bool, recentOnly: Bool, interval: Int? = nil) async -> ([String: Self], SessionUsage?) {
        if let interval, !(0..<range.bins).contains(interval) { return ([:], nil) }
        let since = now.addingTimeInterval(recentOnly ? -RecentWork.lookback : -range.seconds)
        let step = range.seconds / Double(range.bins)
        let reviewStart = since.addingTimeInterval(Double(interval ?? 0) * step)
        let reviewEnd = interval == nil ? now : reviewStart.addingTimeInterval(step)
        func local(_ url: URL) -> Bool {
            url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path
        }
        let files = [root.appendingPathComponent("usage-prices.json"),
                     Bundle.main.url(forResource: "usage-prices", withExtension: "json")].compactMap { $0 }
        let catalog = AccountUsageReader.loadPrices(from: files)
        var streams = Set<String>()
        var result = [String: Self]()
        var captures = [String: [(key: String, account: Account, digest: Data)]]()
        func start(_ account: Account) -> Date { account.lastAuthenticatedAt ?? account.createdAt }
        for (key, account) in accounts.sorted(by: {
            start($0.value) == start($1.value) ? $0.key < $1.key : start($0.value) < start($1.value)
        }) {
            if Task.isCancelled { break }
            guard let ref = UUID(uuidString: account.credentialRef) else { continue }
            let home = root.appendingPathComponent("accounts").appendingPathComponent(account.credentialRef)
            let provider = account.vendorID
            guard local(home) else { continue }
            let snapshot: LocalUsageArchive.Snapshot
            let stream: String
            if provider == "codex" || provider == "claude" {
                let file = home.appendingPathComponent("usage-match")
                let directory = root.appendingPathComponent("tracking")
                guard local(file), local(directory.appendingPathComponent("account-usage.sqlite")),
                      let digest = currentMatch(file, for: account) else { continue }
                captures[provider, default: []].append((key, account, digest))
                result[key] = Self(events: [], catalog: nil, now: now, range: range, since: start(account))
                continue
            } else {
                guard provider == "grok" || provider == "agy" else { continue }
                stream = provider + "/" + ref.uuidString
                let paths = provider == "grok" ? ["sessions", ".grok/sessions"] : [".gemini/antigravity-cli/conversations"]
                let roots = paths.map { home.appendingPathComponent($0) }.filter(local)
                let directory = root.appendingPathComponent("usage-history")
                let scope = LocalUsageStore.sourceKey(provider: provider, accountID: account.id)
                guard local(directory.appendingPathComponent(scope + ".json")) else { continue }
                let reader = LocalUsageArchive(directory: directory)
                snapshot = await reader.refresh(provider: provider, roots: roots, scope: scope, now: now, persist: false)
            }
            let include = streams.insert(stream).inserted
            result[key] = Self(events: include ? snapshot.events : [], catalog: catalog, now: now,
                               range: range, since: start(account),
                               notice: include ? snapshot.notice : String(localized: "Duplicate login counted once"))
        }
        let index = includeSessions ? OrcaSessionIndex.load(
            database: root.deletingLastPathComponent().appendingPathComponent("orca/ai-vault/session-search.sqlite"),
            claudeRoot: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects"),
            since: since, enabled: Set(captures.keys), includeLogs: !recentOnly) : nil
        var sessions = index.map { SessionUsage(available: $0.available, inputs: InputReview(completedOnly: !recentOnly)) }
        for activity in result.values { sessions?.unmatched(interval.map { activity.bins[$0] } ?? activity.total) }
        for (provider, members) in captures {
            let directory = root.appendingPathComponent("tracking")
            var owners = [String: (key: String, since: Date)]()
            var missing = Set<String>()
            func visit(_ identity: String, _ event: LocalUsageEvent, _ digest: Data?, _ uniqueOwner: () -> Bool) {
                guard !missing.contains(identity) else { return }
                if owners[identity] == nil {
                    let matches = members.filter { Self.match($0.account, identity) == $0.digest }
                    guard let first = matches.first else { missing.insert(identity); return }
                    owners[identity] = (first.key, start(first.account))
                    for duplicate in matches.dropFirst() {
                        result[duplicate.key]?.notice = String(localized: "Duplicate login counted once")
                    }
                }
                guard let owner = owners[identity], event.date >= owner.since else { return }
                guard let item = result[owner.key]?.record(event, catalog: catalog, now: now, range: range),
                      let index, interval == nil || item.index == interval else { return }
                let legacyRange = min(reviewStart, event.date)...event.date
                var sessionMatch = index.match(provider, event: event.id, digest: digest,
                                               allowLogs: !recentOnly, legacyRange: legacyRange)
                if sessionMatch.origin == .request, sessionMatch.ref != nil, !uniqueOwner() {
                    sessionMatch = (nil, .conflict)
                }
                if recentOnly {
                    sessions?.recordRecent(sessionMatch.ref, member: owner.key, event: event, cost: item.cost, now: now)
                } else {
                    let start = max(reviewStart, owner.since)
                    sessions?.record(sessionMatch.ref, member: owner.key, event: event, cost: item.cost, index: item.index,
                                     review: start < reviewEnd ? DateInterval(start: start, end: reviewEnd) : nil,
                                     tracking: (provider, sessionMatch.origin, reviewEnd))
                }
            }
            let notice = AccountUsageReader.scanWithOwnerCheck(
                provider: provider, directory: directory, start: since, now: now,
                includeID: includeSessions, includeSessions: includeSessions,
                newestFirst: provider == "claude" && includeSessions && !recentOnly, visit: visit)
            if let notice {
                for member in members { result[member.key]?.notice = notice }
            }
        }
        if !recentOnly {
            let incomplete = Set(result.keys.filter { result[$0]?.notice != nil })
            sessions?.inputs.finish(end: reviewEnd, incomplete: incomplete)
        }
        return (result, sessions)
    }
}
