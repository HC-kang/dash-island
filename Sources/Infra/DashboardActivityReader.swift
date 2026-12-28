import Foundation
import CryptoKit

extension DashboardActivity {
    // Only the producer resolves provider credentials. A private, account- and
    // login-specific digest lets the read-only dashboard match telemetry keys.
    static func match(_ account: Account, _ identity: String) -> Data {
        let epoch = Int64(account.loginStart.timeIntervalSince1970)
        return Data(SHA256.hash(data: Data("\(account.id)/\(account.vendorID)/\(epoch)/\(identity)".utf8)))
    }

    /// Where the digest of one account lives, unless a link redirects the path.
    private static func matchFile(for account: Account, root: URL) -> URL? {
        guard UUID(uuidString: account.credentialRef) != nil else { return nil }
        let file = CredentialStore.directoryURL(for: account.credentialRef, root: root.appendingPathComponent("accounts"))
            .appendingPathComponent("usage-match")
        return file.isFreeOfSymlinks ? file : nil
    }

    // During reauthentication an old digest can still be on disk. It is not
    // evidence that the new login had no calls.
    static func currentMatch(for account: Account, root: URL) -> Data? {
        guard let url = matchFile(for: account, root: root),
              let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              modified >= account.loginStart,
              let digest = try? Data(contentsOf: url), digest.count == 32 else { return nil }
        return digest
    }

    static func publishMatch(account: Account, identity: String) {
        let root = CredentialStore.appSupportURL
        let key = match(account, identity)
        guard let url = matchFile(for: account, root: root), currentMatch(for: account, root: root) != key else { return }
        do {
            try CredentialStore.writeOwnerOnly(key, to: url)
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
            guard let reading = readings[key], reading.notice == nil,
                  RecentWork.hasBothWindows(since: account.loginStart, now: now) else { return key }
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
        let reviewStart = since.addingTimeInterval(Double(interval ?? 0) * range.step)
        let reviewEnd = interval == nil ? now : reviewStart.addingTimeInterval(range.step)
        let catalog = AccountUsageReader.loadPrices(in: root)
        var streams = Set<String>()
        var result = [String: Self]()
        var captures = [String: [(key: String, account: Account, digest: Data)]]()
        for (key, account) in accounts.sorted(by: { ($0.value.loginStart, $0.key) < ($1.value.loginStart, $1.key) }) {
            if Task.isCancelled { break }
            guard let ref = UUID(uuidString: account.credentialRef) else { continue }
            let home = root.appendingPathComponent("accounts").appendingPathComponent(account.credentialRef)
            let provider = account.vendorID
            guard home.isFreeOfSymlinks else { continue }
            let snapshot: LocalUsageArchive.Snapshot
            let stream: String
            if OrcaPreflight.services.contains(provider) {
                guard AccountUsageReader.database(in: root.appendingPathComponent("tracking")).isFreeOfSymlinks,
                      let digest = currentMatch(for: account, root: root) else { continue }
                captures[provider, default: []].append((key, account, digest))
                result[key] = Self(events: [], catalog: nil, now: now, range: range, since: account.loginStart)
                continue
            } else {
                guard provider == "grok" || provider == "agy" else { continue }
                stream = provider + "/" + ref.uuidString
                let roots = LocalUsageStore.logFolders(provider).map { home.appendingPathComponent($0) }.filter(\.isFreeOfSymlinks)
                let directory = root.appendingPathComponent("usage-history")
                let scope = LocalUsageStore.sourceKey(provider: provider, accountID: account.id)
                guard directory.appendingPathComponent(scope + ".json").isFreeOfSymlinks else { continue }
                let reader = LocalUsageArchive(directory: directory)
                snapshot = await reader.refresh(provider: provider, roots: roots, scope: scope, now: now, persist: false)
            }
            let include = streams.insert(stream).inserted
            result[key] = Self(events: include ? snapshot.events : [], catalog: catalog, now: now,
                               range: range, since: account.loginStart,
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
                    owners[identity] = (first.key, first.account.loginStart)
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
