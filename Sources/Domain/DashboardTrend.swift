import Foundation

/// Records only matched local usage. No login, provider request or file write.
struct DashboardReadings: Sendable {
    var report: StatusExport
    var history: [String: QuotaHistory] = [:]
    var accounts: [String: Account] = [:]

    /// Older writers use poll completion time. Accept a small positive delay
    /// only with matching labels, percentages and reset boundaries.
    static func matchesReport(_ row: StatusExport.Account, snapshot: UsageSnapshot, date: Date) -> Bool {
        let gap = date.timeIntervalSince(snapshot.fetchedAt)
        if abs(gap) < 1 { return true }
        guard (1...5).contains(gap), !row.windows.isEmpty else { return false }
        return row.windows.allSatisfy { w in
            let matches = snapshot.allWindows.filter { $0.displayLabel == w.label && $0.isReported }
            guard matches.count == 1, let sample = matches.first,
                  abs(sample.usedFraction * 100 - Double(w.usedPercent)) <= 1 else { return false }
            switch (sample.resetAt, w.resetAt) {
            case (nil, nil): return true
            case (.some(let a), .some(let b)): return abs(a.timeIntervalSince(b)) < 1
            default: return false
            }
        }
    }

    static func load(root: URL, verifying key: String? = nil) -> Self? {
        func bytes(_ relative: String, limit: Int = 2_000_000) -> Data? {
            let file = root.appendingPathComponent(relative)
            guard file.resolvingSymlinksInPath().standardizedFileURL.path ==
                    root.resolvingSymlinksInPath().appendingPathComponent(relative).standardizedFileURL.path,
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit
            else { return nil }
            return try? Data(contentsOf: file)
        }
        guard let data = bytes("status.json"), let source = try? UsageOverview.read(data) else { return nil }
        var result = Self(report: source)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let list = bytes("accounts.json"), let accounts = try? decoder.decode([Account].self, from: list)
        else { return result }
        for (i, row) in source.accounts.enumerated() {
            if let key, key != row.dashboardID { continue }
            let matches = accounts.filter { $0.id.short == row.id }
            guard matches.count == 1, let account = matches.first, row.vendor == account.vendorID,
                  row.label == account.label, let date = row.lastSuccessAt,
                  UUID(uuidString: account.credentialRef) != nil,
                  date >= (account.lastAuthenticatedAt ?? account.createdAt),
                  !row.windows.isEmpty else { continue }
            result.accounts[row.dashboardID] = account
            // A status/cache race must not hide the long-term measurements.
            if key == nil, let records = bytes("quota-history/" + account.id.uuidString + ".json", limit: 8_000_000),
               let log = try? JSONDecoder().decode(QuotaHistory.self, from: records) {
                var history = QuotaHistory()
                let since = max(account.lastAuthenticatedAt ?? account.createdAt, date.addingTimeInterval(-QuotaHistory.retention))
                for window in row.windows where row.windows.filter({ $0.label == window.label }).count == 1 {
                    history.samples[window.label] = log.samples[window.label]?.filter {
                        (0...1).contains($0.used) && $0.at >= since && $0.at <= date.addingTimeInterval(1)
                    }.sorted { $0.at < $1.at }
                }
                result.history[row.dashboardID] = history
            }
            guard let cache = bytes("accounts/" + account.credentialRef + "/" + CredentialStore.lastGoodFileName),
                  let snapshot = UsageOrchestrator.decodeLastGood(cache),
                  matchesReport(row, snapshot: snapshot, date: date),
                  snapshot.fetchedAt >= (account.lastAuthenticatedAt ?? account.createdAt),
                  !row.windows.isEmpty else { continue }
            var updated = row
            updated.plan = row.plan ?? StatusExport.Account.tier(snapshot.plan)
            if updated.passes == nil, let n = snapshot.resetCreditsAvailable, n >= 0 {
                updated.passes = n > 0 ? [ResetPass(scope: .unknown, count: n)] : []
            }
            if snapshot.ordinaryUsageAllowed == false { updated.accessDenied = true }
            if snapshot.ordinaryUsageAllowed == false || snapshot.monthlyLookupFailed == true { updated.stale = true }
            for j in row.windows.indices {
                let window = row.windows[j]
                let found = snapshot.allWindows.filter { $0.displayLabel == window.label && $0.isReported }
                guard found.count == 1, let value = found.first,
                      abs(Double(window.usedPercent) - value.usedFraction * 100) <= 1 else { continue }
                updated.windows[j].limit = window.limit ?? value.limitTokens
                updated.windows[j].blocked = window.blocked ?? value.accessBlocked
                updated.windows[j].cached = window.cached ?? value.cached
            }
            result.report.accounts[i] = updated
        }
        return result
    }
}

struct DashboardTrend {
    typealias Sample = QuotaHistory.Sample
    var samples: [Sample]
    var rate: Double?
    var span: Int = 0

    // Codex can report the same weekly reset two seconds apart. Never join
    // expired windows, even if the next reported timestamp is very close.
    static func sameReset(_ previous: Date, _ reset: Date, vendor: String?, label: String,
                          observed: Date, tolerance: TimeInterval) -> Bool {
        let allowed: TimeInterval = vendor == "codex" && label == "wk" ? 2 : tolerance
        return previous > observed && reset > observed && abs(previous.timeIntervalSince(reset)) <= allowed
    }

    init(samples: [Sample], window: StatusExport.Window, at date: Date?, current: Bool, now: Date,
         vendor: String? = nil) {
        self.samples = []
        guard let date else { return }
        let latest = Sample(at: date, used: Double(window.usedPercent) / 100)
        var points = [latest]
        let period: TimeInterval? = window.label == "wk" ? 604800 : window.label == "5h" ? 18000 : nil
        let start = period.flatMap { seconds in window.resetAt?.addingTimeInterval(-seconds) }
        for sample in samples.reversed() {
            guard let next = points.last else { break }
            let gap = next.at.timeIntervalSince(sample.at)
            guard sample.at >= (start ?? .distantPast),
                  sample.resetAt.map({ reset in window.resetAt.map {
                      Self.sameReset(reset, $0, vendor: vendor, label: window.label, observed: date, tolerance: 1)
                  } ?? false }) ?? true,
                  sample.used <= next.used + 0.005 else { break }
            if gap < 120 { continue }
            guard gap <= 1800, date.timeIntervalSince(sample.at) <= 3600,
                  (0...1).contains(sample.used) else { break }
            points.append(sample)
        }
        self.samples = points.reversed()
        guard current, window.blocked != true, window.cached != true, let reset = window.resetAt,
              reset > now, window.usedPercent < 100, points.count >= 3, let first = points.last else { return }
        let elapsed = date.timeIntervalSince(first.at)
        guard elapsed >= 600 else { return }
        span = Int(elapsed / 60)
        let delta = latest.used - first.used
        guard delta >= 0.01 - 1e-9 else { return }
        let recent = points[1]
        let recentRate = (latest.used - recent.used) / date.timeIntervalSince(recent.at)
        rate = max(delta / elapsed, recentRate) * 360000
    }

    static func example(_ window: StatusExport.Window, now: Date) -> [Sample] {
        [0.0, 0.08, 0.2, 0.22, 0.42, 0.52, 0.55, 0.7, 0.84, 0.9].enumerated().map { i, gain in
            let value = Double(window.usedPercent) / 100
            return Sample(at: now.addingTimeInterval(Double(i - 10) * 300),
                          used: max(0, value - (1 - gain) * min(value, window.label == "5h" ? 0.09 : 0.15)))
        }
    }
}

/// Keep exact poll times for model windows for which the older app has no history.
struct DashboardSession {
    var readings: [String: [String: [QuotaHistory.Sample]]] = [:]
    private var resets: [String: [String: Date]] = [:]
    private var seen = Set<String>()
    private var isolated = Set<String>()

    func allowsArchive(_ row: StatusExport.Account, label: String) -> Bool {
        !isolated.contains(row.dashboardID + "/" + label)
    }

    private var logins: [String: Account] = [:]

    mutating func update(_ source: StatusExport, accounts: [String: Account] = [:]) {
        for key in Set(logins.keys).union(accounts.keys) where logins[key] != accounts[key] {
            readings[key] = nil
            resets[key] = nil
            seen = seen.filter { !$0.hasPrefix(key + "/") }
            isolated = isolated.filter { !$0.hasPrefix(key + "/") }
        }
        logins = accounts
        let alive = Set(source.accounts.map(\.dashboardID))
        readings = readings.filter { alive.contains($0.key) }
        resets = resets.filter { alive.contains($0.key) }
        for row in source.accounts {
            let key = row.dashboardID
            guard let at = row.lastSuccessAt, !row.stale, row.health == "ok" else {
                readings[key] = nil
                resets[key] = nil
                continue
            }
            var next = [String: [QuotaHistory.Sample]]()
            var boundaries = [String: Date]()
            for window in row.windows {
                let label = window.label
                guard window.cached != true, window.blocked != true, let reset = window.resetAt, reset > at,
                      row.windows.filter({ $0.label == label }).count == 1 else { continue }
                let series = key + "/" + label
                let same = resets[key]?[label].map {
                    DashboardTrend.sameReset($0, reset, vendor: row.vendor, label: label, observed: at, tolerance: row.vendor == "claude" ? 1 : 0)
                } ?? false
                if seen.contains(series), !same {
                    isolated.insert(series)
                }
                seen.insert(series)
                let point = QuotaHistory.Sample(at: at, used: Double(window.usedPercent) / 100, resetAt: reset)
                var list = same ? readings[key]?[label] ?? [] : []
                if let last = list.last, last.at > at || last.used > point.used {
                    isolated.insert(series)
                    list = []
                }
                if list.last?.at != at { list.append(point) }
                next[label] = Array(list.suffix(60))
                boundaries[label] = reset
            }
            readings[key] = next
            resets[key] = boundaries
        }
    }
}
