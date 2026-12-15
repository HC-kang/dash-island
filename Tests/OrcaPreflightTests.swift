import Foundation

enum OrcaPreflightSuite {
    static func run() -> Int {
        var failures = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var report = UsageOverview.examples(at: now)
        report.accounts = Array(report.accounts.prefix(2))
        let book = DashboardBook.demo(report)
        let anchor = report.accounts[0], other = report.accounts[1]
        var history = [String: QuotaHistory]()
        for row in report.accounts {
            var log = QuotaHistory()
            for w in row.windows {
                log.samples[w.label] = [2, 1].map { offset in
                    .init(at: now.addingTimeInterval(-300 * Double(offset)),
                          used: Double(w.usedPercent - offset) / 100, resetAt: w.resetAt)
                }
            }
            history[row.dashboardID] = log
        }
        let both: Set<String> = [anchor.dashboardID, other.dashboardID]
        func advice(_ data: StatusExport, _ settings: DashboardBook, _ keys: Set<String>,
                    _ minutes: Int = 20, _ fable: Bool = false, _ age: Double = 0) -> OrcaPreflight.Advice? {
            let snapshot = OrcaPreflight(readings: .init(report: data, history: history),
                links: ["claude": .init(selected: anchor.dashboardID, available: keys)], checked: now)
            return snapshot.advice(vendor: "claude", book: settings, minutes: minutes, fable: fable,
                                   now: now.addingTimeInterval(age))
        }
        failures += check("Orca prioritizes a viable current account and keeps replay separate from a pace pick") {
            try assertEqual(advice(report, book, both)?.pick?.id, anchor.id)
            var log = history[anchor.dashboardID]!
            for w in anchor.windows {
                let fraction = Double(w.usedPercent)/100
                log.samples[w.label] = [
                    .init(at: now.addingTimeInterval(-1200), used: fraction - 0.08, resetAt: w.resetAt),
                    .init(at: now, used: fraction, resetAt: w.resetAt)
                ]
            }
            let local = OrcaPreflight(readings: .init(report: report, history: [anchor.dashboardID:log]),
                                      links: ["claude": .init(selected: anchor.dashboardID, available: both)], checked: now)
            let result = local.advice(vendor: "claude", book: book, minutes: 20, fable: false, now: now)
            try assertTrue(result?.pick == nil)
            try assertEqual(result?.replay?.remaining, 14)
            try assertTrue(local.advice(vendor: "claude", book: book, minutes: 180, fable: false, now: now)?.replay == nil)
        }
        failures += check("Parallel work requires a verified active login and an idle matched peer; it never reserves or changes the primary pick") {
            var x = report
            for i in x.accounts.indices { x.accounts[i].uniqueLogin = true }
            x.accounts[1].lastIncreaseAt = nil
            func checkPair(_ seconds: Double) throws {
                let reply = advice(x, book, both, 20, false, seconds)
                try assertEqual(reply?.pick?.id, anchor.id)
                try assertEqual(reply?.parallel?.id, seconds < 180 ? other.id : nil)
                try assertTrue(reply?.alternative == nil)
            }
            try assertTrue(advice(x, book, both)?.parallel == nil)
            x.accounts[0].verifiedCallAt = now
            for seconds: Double in [1,30,180] { try checkPair(seconds) }
            let linked = OrcaPreflight(readings: .init(report: x, history: history),
                                       links: ["claude": .init(selected: anchor.dashboardID, available: both)], checked: now)
            try assertTrue(linked.advice(vendor: "claude", book: book, minutes: 20, fable: false,
                                         now: now, reserved: [other.id])?.parallel == nil)
            let brief = OrcaBrief.start(advice(x, book, both)!, checked: now, now: now, minutes: 20)
            try assertTrue(brief.tooltip.contains(other.label))
            try assertEqual(brief.until, now.addingTimeInterval(180).timeIntervalSince1970 * 1000)
            try assertTrue(advice(x, book, both, 20, true)?.parallel == nil)
            try assertTrue(advice(x, book, [anchor.dashboardID])?.parallel == nil)
            try assertTrue(advice(x, DashboardBook(), both)?.parallel == nil)
            try assertTrue(advice(x, book, both, 90)?.parallel == nil)
            x.accounts[1].verifiedCallAt = now
            try assertTrue(advice(x, book, both)?.parallel == nil)
            x.accounts[1].verifiedCallAt = nil
            x.accounts[1].uniqueLogin = false
            try assertTrue(advice(x, book, both)?.parallel == nil)
            x.accounts[1].uniqueLogin = true
            x.accounts[1].stale = true
            try assertTrue(advice(x, book, both)?.parallel == nil)
        }
        failures += check("Orca display bounds include UTF-16 and reject control characters") {
            let value = OrcaBrief.clipped("A\nB" + String(repeating: "🎻", count: 50), 64)
            try assertTrue(value.hasPrefix("AB") && value.utf16.count <= 64)
        }
        failures += check("Orca only recommends a matched, safe peer in the same assigned group") {
            var x = report
            x.accounts[0].windows[0].usedPercent = 99
            let risk = advice(x, book, both)
            try assertTrue(risk?.selected.fit.atRisk == true)
            try assertEqual(risk?.alternative?.id, other.id)
            try assertTrue(advice(x, book, [anchor.dashboardID])?.alternative == nil)
            try assertTrue(advice(x, book, both, 90)?.alternative == nil)
            try assertTrue(advice(x, DashboardBook(), both)?.alternative == nil)
            var moved = book
            moved.profiles[other.dashboardID]?.folder = book.folders[0].id
            try assertTrue(advice(x, moved, both)?.alternative == nil)
            x.accounts[1].stale = true
            try assertTrue(advice(x, book, both)?.alternative == nil)
        }
        failures += check("Orca isolates Fable, expires the selection and withholds stale guidance") {
            try assertTrue(advice(report, book, both)?.alternative == nil)
            let fable = advice(report, book, both, 20, true)
            try assertEqual(fable?.selected.state, .full)
            try assertEqual(fable?.alternative?.id, other.id)
            try assertTrue(advice(report, book, both, 20, true, 301) == nil)
            var x = report
            x.accounts[0].lastSuccessAt = now.addingTimeInterval(-301)
            try assertEqual(advice(x, book, both, 20, true)?.selected.state, .incomplete)
            try assertTrue(advice(x, book, both, 20, true)?.alternative == nil)
        }
        failures += check("Orca drops a recommendation when the remaining safe span gets shorter than the task") {
            var data = report
            data.accounts[0].windows[0].resetAt = now.addingTimeInterval(1260)
            var h = history
            for i in [0,1] { h[anchor.dashboardID]?.samples["5h"]?[i].resetAt = data.accounts[0].windows[0].resetAt }
            let snapshot = OrcaPreflight(readings: .init(report: data, history: h),
                links: ["claude": .init(selected: anchor.dashboardID, available: both)], checked: now)
            guard let reply = snapshot.advice(vendor: "claude", book: book, minutes: 20, fable: false, now: now)
            else { try assertTrue(false); return }
            let brief = OrcaBrief.start(reply, checked: now, now: now, minutes: 20)
            try assertEqual(brief.tone, "accent")
            try assertEqual(brief.until, (now.timeIntervalSince1970 + 60) * 1000)
        }
        failures += check("Orca invalidates changed logins and rechecks the newest limits") {
            var user = Account(id: UUID(), vendorID: anchor.vendor, label: anchor.label, credentialRef: UUID().uuidString,
                               sortIndex: 0, createdAt: now.addingTimeInterval(-5000), lastAuthenticatedAt: nil)
            var source = report
            source.accounts[0].id = user.id.short
            let key = source.accounts[0].dashboardID
            let snapshot = OrcaPreflight(readings: .init(report: source, accounts: [key:user]),
                links: ["claude": .init(selected: key, available: [key])], checked: now)
            source.accounts[0].windows[0].usedPercent = 100
            let revised = snapshot.replacingLimits(source, accounts: [user], now: now)
            try assertEqual(revised?.advice(vendor: "claude", book: book, minutes: 90, fable: false, now: now)?.selected.state, .full)
            try assertTrue(snapshot.replacingLimits(source, accounts: [], now: now) == nil)
            user.lastAuthenticatedAt = now
            try assertTrue(snapshot.replacingLimits(source, accounts: [user], now: now) == nil)
        }
        failures += check("Orca matches a new live login against ISO 8601 storage without losing the service") {
            var live = Account(id: UUID(), vendorID: anchor.vendor, label: anchor.label, credentialRef: UUID().uuidString,
                               sortIndex: 0, createdAt: now.addingTimeInterval(-75.8), lastAuthenticatedAt: now.addingTimeInterval(-1.25))
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            encoder.dateEncodingStrategy = .iso8601
            decoder.dateDecodingStrategy = .iso8601
            let stored = try decoder.decode(Account.self, from: encoder.encode(live))
            var source = report
            source.accounts[0].id = live.id.short
            let key = source.accounts[0].dashboardID
            let snapshot = OrcaPreflight(readings: .init(report: source, accounts: [key: stored]),
                links: ["claude": .init(selected: key, available: [key])], checked: now)
            try assertTrue(snapshot.replacingLimits(source, accounts: [live], now: now) != nil)
            live.lastAuthenticatedAt = now
            try assertTrue(snapshot.replacingLimits(source, accounts: [live], now: now) == nil)
        }
        failures += check("Orca counts local attention without inferring a session login") {
            let data = Data(#"{"result":{"truncated":false,"agents":[{"agent":"claude","state":"waiting"},{"agent":"claude","state":"blocked"},{"agent":"codex","state":"working"}]}}"#.utf8)
            try assertEqual(OrcaAccountReader.counts(data)?["claude"], .init(working: 0, waiting: 2))
            try assertEqual(OrcaAccountReader.counts(data)?["codex"], .init(working: 1, waiting: 0))
            try assertTrue(OrcaAccountReader.counts(Data(#"{"result":{"truncated":true,"agents":[]}}"#.utf8)) == nil)
        }
        failures += check("Orca rejects ambiguous logins, stale digests, foreign runtimes and workspace mismatches") {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: root) }
            let active = UUID().uuidString, provider = UUID().uuidString
            var entries = [String: Account]()
            func add(_ vendor: String, _ org: String = "") throws -> Account {
                let account = Account(id: UUID(), vendorID: vendor, label: "Sample", credentialRef: UUID().uuidString,
                                      sortIndex: 0, createdAt: .distantPast, lastAuthenticatedAt: nil)
                let home = root.appendingPathComponent("accounts/" + account.credentialRef)
                try fm.createDirectory(at: home, withIntermediateDirectories: true)
                let identity = AccountUsageReader.identity(provider: vendor, account: provider, organization: org)!
                try DashboardActivity.match(account, identity).write(to: home.appendingPathComponent("usage-match"))
                entries[account.id.short] = account
                return account
            }
            func join(_ vendor: String, _ row: [String:String]) throws -> OrcaPreflight.Link? {
                let service: [String:Any] = ["accounts":[row], "activeAccountIdsByRuntime":["host":active]]
                let data = try JSONSerialization.data(withJSONObject: ["result":[vendor:service]])
                return try OrcaAccountReader.join(data, accounts: entries, dash: root, support: root)[vendor]
            }
            let account = try add("codex")
            let good = ["id":active,"providerAccountId":provider,"workspaceAccountId":provider,"managedHomeRuntime":"host"]
            try assertEqual(try join("codex", good)?.selected, account.id.short)
            var bad = good
            bad["managedHomeRuntime"] = "wsl"
            try assertTrue(try join("codex", bad) == nil)
            bad = good
            bad["workspaceAccountId"] = "different"
            try assertTrue(try join("codex", bad) == nil)
            entries[account.id.short]?.lastAuthenticatedAt = .distantFuture
            try assertTrue(try join("codex", good) == nil)
            entries[account.id.short] = account
            _ = try add("codex")
            try assertTrue(try join("codex", good) == nil)
            let org = UUID().uuidString
            let claude = try add("claude", org)
            let home = root.appendingPathComponent("orca/claude-profiles/" + active + "/home")
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            let profile = ["accountUuid":provider, "organizationUuid":org, "emailAddress":"sample@example.invalid"]
            try JSONSerialization.data(withJSONObject:["oauthAccount":profile]).write(to: home.appendingPathComponent(".claude.json"))
            var row = ["id":active,"organizationUuid":org,"home":home.path,"email":"sample@example.invalid","managedAuthRuntime":"host"]
            try assertEqual(try join("claude", row)?.selected, claude.id.short)
            row["organizationUuid"] = UUID().uuidString
            try assertTrue(try join("claude", row) == nil)
            row["organizationUuid"] = org
            row["home"] = root.path
            try assertTrue(try join("claude", row) == nil)
        }
        failures += check("Codex weekly jitter keeps the trend but never bridges a real reset or decline") {
            let reset = now.addingTimeInterval(50000)
            let window = StatusExport.Window(label: "wk", usedPercent: 21, resetAt: reset)
            func rate(_ offset: Double, _ vendor: String = "codex", _ prior: Double = 0.20) -> Double? {
                let points = [QuotaHistory.Sample(at: now.addingTimeInterval(-1800), used: 0.19, resetAt: reset),
                              QuotaHistory.Sample(at: now.addingTimeInterval(-900), used: prior, resetAt: reset.addingTimeInterval(offset))]
                return DashboardTrend(samples: points, window: window, at: now, current: true, now: now, vendor: vendor).rate
            }
            try assertTrue(rate(2) != nil)
            try assertTrue(rate(3) == nil && rate(2, "claude") == nil && rate(2, "codex", 0.22) == nil)
            try assertTrue(!DashboardTrend.sameReset(now, now.addingTimeInterval(1), vendor: "codex",
                                                     label: "wk", observed: now, tolerance: 0))
            var stream = DashboardSession()
            var data = UsageOverview.examples(at: now)
            stream.update(data)
            let key = data.accounts[2].dashboardID
            data.accounts[2].windows[1].resetAt?.addTimeInterval(2)
            data.accounts[2].lastSuccessAt = now.addingTimeInterval(120)
            stream.update(data)
            try assertEqual(stream.readings[key]?["wk"]?.count, 2)
        }
        return failures
    }
}
