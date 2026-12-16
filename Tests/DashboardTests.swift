import Foundation

enum DashboardSuite {
    @MainActor static func run() -> Int {
        var failures = ReplaySuite.run()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sample = UsageOverview.examples(at: now)
        let book = DashboardBook.demo(sample)
        let anchor = sample.accounts[0]
        let peer = sample.accounts[1]

        func plan(_ data: StatusExport = sample, _ settings: DashboardBook = book, _ period: String = "wk") -> DashboardPlan {
            DashboardPlan(book: settings, export: data, anchor: data.accounts[0], label: period, now: now)
        }

        failures += check("distinguish visible names only when the same service spans different groups") {
            var groups = book
            var twin = peer
            twin.label = "  " + anchor.label.uppercased()
            let rows = [anchor, twin]
            try assertTrue(!groups.needsGroupLabel(anchor, among: rows))
            groups.profiles[twin.dashboardID]?.folder = book.folders[0].id
            try assertTrue(groups.needsGroupLabel(anchor, among: rows))
            try assertTrue(groups.needsGroupLabel(twin, among: rows))
            try assertTrue(!groups.needsGroupLabel(anchor, among: [anchor]))
            twin.vendor = "codex"
            try assertTrue(!groups.needsGroupLabel(anchor, among: [anchor, twin]))
        }
        failures += check("warn about the earliest peer within the chosen group, ignoring stale and unrelated usage") {
            var data = sample
            var groups = book
            data.accounts[0].windows[1].usedPercent = 100
            data.accounts[1].windows[1].usedPercent = 90
            var other = peer
            other.id += "-second"
            other.windows[1].usedPercent = 94
            data.accounts.append(other)
            groups.profiles[other.dashboardID] = .init(folder: book.profile(peer).folder)
            func next() -> DashboardPlan.Entry? {
                let current = DashboardPlan(book: groups, export: data, anchor: data.accounts[0], label: "wk",
                                            now: now, minutes: 90, example: true)
                return current.nextInterruption(excluding: anchor.id)?.entry
            }
            try assertEqual(next()?.id, other.id)
            groups.profiles[other.dashboardID]?.folder = book.folders[0].id
            try assertEqual(next()?.id, peer.id)
            data.accounts[1].stale = true
            try assertTrue(next() == nil)
        }

        failures += check("dashboard opens on verified current work, prioritizes danger, never crosses a filter") {
            var rows = Array(sample.accounts.prefix(2))
            let ids = Set(rows.map(\.dashboardID))
            func focus(_ scope: [StatusExport.Account], matched: Set<String>) -> String? {
                DashboardPlan.initialAccount(in: scope, generated: now, now: now, minutes: 90,
                                             history: [:], session: .init(), matched: matched)
            }
            try assertEqual(focus(rows, matched: ids), nil)
            for i in rows.indices {
                rows[i].verifiedCallAt = now.addingTimeInterval(i == 0 ? -90 : -2)
                rows[i].uniqueLogin = true
            }
            try assertEqual(focus(rows, matched: ids), peer.id)
            rows[0].windows[0].usedPercent = 100
            try assertEqual(focus(rows, matched: ids), anchor.id)
            try assertEqual(focus([rows[1]], matched: ids), peer.id)
            try assertEqual(focus(rows, matched: [peer.dashboardID]), peer.id)
            rows[0].stale = true
            rows[1].verifiedCallAt = now.addingTimeInterval(-180)
            try assertEqual(focus(rows, matched: ids), nil)
            rows[1].verifiedCallAt = now.addingTimeInterval(1)
            try assertEqual(focus(rows, matched: ids), nil)
            rows[1].verifiedCallAt = now
            rows[1].uniqueLogin = false
            try assertEqual(focus(rows, matched: ids), nil)
        }
        failures += check("keep a fit even when a different account resets first, suggest one idle peer on depletion") {
            var data = sample
            var groups = book
            var eligible = Set(data.accounts.map(\.dashboardID))
            var history = [String: QuotaHistory]()
            for i in 0...1 {
                data.accounts[i].uniqueLogin = true
                data.accounts[i].lastIncreaseAt = nil
                data.accounts[i].windows[1].usedPercent = 38
                let account = data.accounts[i]
                var log = QuotaHistory()
                for w in account.windows {
                    log.samples[w.label] = [2,1,0].map { n in
                        .init(at: now.addingTimeInterval(-300 * Double(n)), used: Double(w.usedPercent - n)/100, resetAt: w.resetAt)
                    }
                }
                history[account.dashboardID] = log
            }
            func decision(_ label: String = "wk") -> (String?, String?) {
                let p = DashboardPlan(book: groups, export: data, anchor: data.accounts[0], label: label,
                                      now: now, minutes: 20, history: history)
                let e = p.entries.first { $0.id == anchor.id }!
                return (p.recommendation?.id, p.alternative(to: e, eligible: eligible, example: false)?.id)
            }
            try assertEqual(decision().0, peer.id)
            try assertEqual(decision().1, nil)
            data.accounts[0].windows[0].usedPercent = 100
            try assertEqual(decision().1, peer.id)
            data.accounts[1].verifiedCallAt = now
            try assertEqual(decision().1, nil)
            data.accounts[1].verifiedCallAt = nil
            data.accounts[1].lastIncreaseAt = now.addingTimeInterval(-20)
            try assertEqual(decision().1, nil)
            data.accounts[1].lastIncreaseAt = nil
            data.accounts[1].uniqueLogin = nil
            try assertEqual(decision().1, nil)
            data.accounts[1].uniqueLogin = true
            eligible.remove(peer.dashboardID)
            try assertEqual(decision().1, nil)
            eligible.insert(peer.dashboardID)
            try assertEqual(decision("Fable").1, peer.id)
            data.accounts[1].windows.removeLast()
            try assertEqual(decision("Fable").1, nil)
            groups.profiles[peer.dashboardID]?.folder = book.folders[0].id
            try assertEqual(decision().1, nil)
            groups = book
            groups.folders.removeLast()
            try assertEqual(decision().1, nil)
        }

        failures += check("the visible notch group owns the warning even when another group runs out first") {
            let one = UUID(), two = UUID()
            var groups = book
            func warning(_ id: UUID) -> ActiveQuotaRisk {
                .init(id: id, vendor: "claude", label: "Work", window: "wk", out: nil,
                      expires: now.addingTimeInterval(10), reset: now.addingTimeInterval(300))
            }
            let risks = [warning(one), warning(two)]
            let home = groups.folders[0].id, office = groups.folders[1].id
            groups.profiles["claude/" + one.short] = .init(folder: home)
            groups.profiles["claude/" + two.short] = .init(folder: office)
            try assertEqual(ActiveQuotaRisk.firstVisible(risks, group: nil, book: groups, now: now)?.id, one)
            try assertEqual(ActiveQuotaRisk.firstVisible(risks, group: office, book: groups, now: now)?.id, two)
            try assertEqual(ActiveQuotaRisk.firstVisible([risks[0]], group: office, book: groups, now: now), nil)
            try assertEqual(ActiveQuotaRisk.firstVisible(risks, group: office, book: groups, now: now.addingTimeInterval(10)), nil)
        }
        failures += check("show the blocking trend unless a different period was explicitly pinned") {
            var row = anchor
            func trend(_ choice: String = "") -> String {
                row.trendPeriod(choice: choice, current: true, now: now, minutes: 90, history: nil, session: .init(), example: true)
            }
            try assertEqual(trend(), "wk")
            row.windows[0].usedPercent = 96
            try assertEqual(trend(), "5h")
            try assertEqual(trend("wk"), "wk")
            row.windows[0].usedPercent = 100
            try assertEqual(trend(), "5h")
            try assertEqual(trend("Fable"), "Fable")
            row = sample.accounts.last!
            row.windows[1].usedPercent = 100
            try assertEqual(trend(), "Gemini Flash")
            try assertEqual(trend("Gemini Pro"), "Gemini Pro")
        }

        failures += check("show a historical comparison only for a fresh unknown pace, never promote it to a pick") {
            var row = anchor
            row.windows = [row.windows[1]]
            row.claudeWeeklyOnly = true
            var log = QuotaHistory()
            for i in 0...6 {
                log.samples["wk", default: []].append(.init(at: now.addingTimeInterval(Double(i - 12) * 900),
                    used: 0.10 + Double(i) * 0.02, resetAt: row.windows[0].resetAt))
            }
            func result(at date: Date) throws -> QuotaReplay? {
                let export = StatusExport(generatedAt: now, accounts: [row])
                let plan = DashboardPlan(book: book, export: export, anchor: row, label: "wk", now: date,
                                         history: [row.dashboardID:log])
                try assertTrue(plan.recommendation == nil)
                return plan.entries[0].comparison(minutes: 90, now: date, generated: now, history: log, session: .init())
            }
            guard case .measured(let margin) = try result(at: now) else { try assertTrue(false); return }
            try assertEqual(margin.peak.points, 12)
            try assertEqual(margin.remaining, 42)
            try assertTrue(margin.conditional)
            try assertEqual(try result(at: now.addingTimeInterval(301)), nil)
            row.windows[0].usedPercent = 98
            guard case .measured(let low) = try result(at: now) else { try assertTrue(false); return }
            try assertEqual(low.remaining, -10)
            row.uniqueLogin = false
            try assertEqual(try result(at: now), nil)
        }

        failures += check("job fit beats a nearer reset, risk on either window rejects an account") {
            var x = sample
            x.accounts[1].windows[1].usedPercent = 99
            var history = [String: QuotaHistory]()
            for account in x.accounts.prefix(2) {
                var log = QuotaHistory()
                for w in account.windows {
                    log.samples[w.label] = [2,1,0].map { n in
                        .init(at: now.addingTimeInterval(-300 * Double(n)), used: Double(w.usedPercent - n)/100, resetAt: w.resetAt)
                    }
                }
                history[account.dashboardID] = log
            }
            func task(_ minutes: Int) -> DashboardPlan {
                DashboardPlan(book: book, export: x, anchor: anchor, label: "wk", now: now, minutes: minutes, history: history)
            }
            let p = task(90)
            try assertEqual(p.recommendation?.id, anchor.id)
            if case .likely(let label, _) = p.recommendation?.fit {
                try assertEqual(label, "5h")
            } else { try assertTrue(false) }
            try assertEqual(p.entries.last?.id, peer.id)
            guard case .interruption("wk", let at) = p.entries.last?.fit else { try assertTrue(false); return }
            try assertEqual(at.timeIntervalSince(now), 300, accuracy: 1)
            try assertTrue(task(180).recommendation == nil)
            try assertTrue(plan(x).recommendation == nil)
            let original = x.accounts[0]
            x.accounts[0].windows[0].usedPercent = 100
            let blocked = task(90)
            try assertTrue(blocked.recommendation == nil)
            try assertEqual(blocked.entries.first { $0.id == original.id }?.state, .full)
            try assertEqual(blocked.firstInterruption, at)
            x.accounts[0] = original
            x.accounts[0].uniqueLogin = false
            try assertEqual(x.accounts[0].dashboardState(label: "wk", current: true, now: now).0, .incomplete)
            try assertEqual(TaskFit.assess(x.accounts[0], label: "wk", now: now, minutes: 20,
                                          history: history[original.dashboardID], session: .init(), example: false), .unknown)
            try assertTrue(task(20).recommendation == nil)
            try assertTrue(task(20).used == nil)
            x.accounts[0].uniqueLogin = true
            x.accounts[0].accessDenied = true
            try assertTrue(task(20).recommendation == nil)
        }
        failures += check("subscription review requires observed reset, excludes gaps and early resets") {
            let a = SubscriptionReview.example(0, now: now), b = SubscriptionReview.example(1, now: now)
            try assertTrue(a.underused && !b.underused)
            try assertEqual(SubscriptionReview.equalCapacityCount([a,b]), 1)
            let end = now.addingTimeInterval(-300)
            let point = QuotaHistory.Sample(at: end.addingTimeInterval(-100), used: 0.3, resetAt: end)
            let next = QuotaHistory.Sample(at: now, used: 0, resetAt: end.addingTimeInterval(604800))
            let gap = QuotaHistory.Sample(at: end.addingTimeInterval(-2000), used: 0.2, resetAt: end)
            try assertTrue(SubscriptionReview(samples: [gap,next], now: now).cycles.isEmpty)
            let high = QuotaHistory.Sample(at: end.addingTimeInterval(-800), used: 1, resetAt: end)
            try assertTrue(SubscriptionReview(samples: [high,point,next], now: now).cycles.isEmpty)
            let one = SubscriptionReview(samples: [point,next], now: now)
            try assertEqual(one.cycles.count, 1)
            try assertTrue(SubscriptionReview.equalCapacityCount([a,one]) == nil)
        }
        failures += check("weighted tier total and deadline use the selected period only") {
            let p = plan()
            try assertEqual(p.used, 55)
            try assertEqual(p.entries.map(\.id), [peer.id, anchor.id])
            try assertEqual(p.entries.last?.deadline, anchor.windows[1].resetAt)
            try assertEqual(plan(sample, book, "5h").used, 67)
            var max = sample
            max.accounts[0].plan = "Max"
            try assertTrue(plan(max, book, "5h").used == nil)
            try assertTrue(plan(sample, book, "Fable").used == nil)
        }
        failures += check("reported counters take precedence, never mix absolute and relative units") {
            var data = sample
            data.accounts[0].windows[1].limit = 100
            data.accounts[1].windows[1].limit = nil
            try assertTrue(plan(data).used == nil)
            data.accounts[1].windows[1].limit = 300
            try assertEqual(plan(data).used, 73)
            data.accounts[1].stale = true
            try assertTrue(plan(data).used == nil)
        }
        failures += check("an unknown tier cannot inherit another tier's weight") {
            var data = sample
            data.accounts[0].plan = nil
            data.accounts[0].windows[1].limit = nil
            try assertTrue(plan(data).used == nil)
            try assertTrue(StatusExport.Account.tier("sensitive-string") == nil)
            try assertEqual(StatusExport.Account.tier("max_5x"), "Max 5x")
        }
        failures += check("account labels may collide but groups and vendors never mix") {
            var data = sample
            data.accounts[1].label = anchor.label
            var settings = book
            settings.profiles[peer.dashboardID]?.folder = book.folders[0].id
            try assertEqual(plan(data, settings).entries.map(\.id), [anchor.id])
            try assertEqual(plan(data, DashboardBook()).entries.count, 1)
            settings.remove(book.folders[1].id)
            try assertTrue(settings.profile(anchor).folder == nil)
            try assertEqual(settings.profiles.count, book.profiles.count)
        }
        failures += check("the gauge and planner both withhold incomplete or blocked windows") {
            for i in 0...5 {
                var data = sample
                switch i {
                case 0: data.accounts[0].windows.removeFirst()
                case 1: data.accounts[0].windows[0].resetAt = now
                case 2: data.accounts[0].windows[1].blocked = true
                case 3: data.accounts[0].windows[0].cached = true
                case 4: data.accounts[0].windows.append(anchor.windows[1])
                default: data.accounts[0].health = "error"
                }
                let row = data.accounts[0]
                let state = row.dashboardState(label: "wk", current: row.current(at: now, generated: now), now: now).0
                try assertEqual(state, .incomplete)
                try assertEqual(plan(data).entries.last?.state, state)
            }
        }
        failures += check("a missing selected model never falls back to a broader limit on refresh") {
            var data = sample
            data.accounts[0].windows.removeLast()
            let label = data.accounts[0].displayPeriod("Fable")
            try assertEqual(label, "Fable")
            try assertEqual(plan(data, book, label).entries.last?.state, .incomplete)
            try assertEqual(data.accounts[0].displayPeriod(""), "wk")
        }
        failures += check("Fable exhaustion leaves general work available and spare peers take precedence") {
            try assertEqual(plan().entries.last?.state, .ready)
            let f = plan(sample, book, "Fable")
            try assertEqual(f.entries.last?.state, .full)
            try assertEqual(f.advice(f.tickets[0]), String(localized: "Use spare capacity first"))
        }
        failures += check("a Fable pass cannot remove a weekly block, latest blocker wins") {
            var data = sample
            data.accounts[0].windows[1].usedPercent = 100
            data.accounts[0].windows[1].resetAt = now.addingTimeInterval(500000)
            let f = plan(data, book, "Fable")
            try assertEqual(f.entries.last?.deadline, data.accounts[0].windows[1].resetAt)
            try assertEqual(f.advice(f.tickets[0]), String(localized: "Other limits still block use"))
        }
        failures += check("daily budget and earlier narrow passes protect broader inventory") {
            let p = plan()
            try assertTrue(p.entries.first?.dailyPoints(at: now) == nil)
            try assertTrue(p.entries.last?.dailyPoints(at: now) != nil)
            var data = sample
            data.accounts[1].windows[2].usedPercent = 100
            let f = plan(data, book, "Fable")
            try assertEqual(f.advice(f.tickets[1]), String(localized: "Keep this pass. Check Fable passes first."))
        }
        failures += check("manual inventory replaces reported stock and expires without redemption") {
            var settings = book
            settings.profiles[anchor.dashboardID]?.passes = [.init(scope: .all, count: 2, expiry: now)]
            let p = plan(sample, settings)
            try assertEqual(p.tickets.count, 1)
            try assertEqual(p.advice(p.tickets[0]), String(localized: "Expired"))
        }
        failures += check("only known Claude grant scopes are used and no server ID is exported") {
            let data = Data(#"{"cedar_ember":{"next_grant_id":"secret","at_limit":true,"grants":[{"id":"secret","clears":["fable"],"resets_left":2},{"id":"other","clears":["unexpected"],"resets_left":1}]}}"#.utf8)
            let passes = ClaudeAdapter.parseLimitResetOffer(data)?.passes ?? []
            try assertEqual(passes.map(\.scope), [.fable,.unknown])
            try assertEqual(passes.map(\.unavailable), [false,true])
            let text = String(decoding: try JSONEncoder().encode(passes), as: UTF8.self)
            try assertTrue(!text.contains("secret"))
        }
        failures += check("global tracker ignores other timestamps, markup changes and future resets") {
            func read(_ field: String, _ date: String) -> Date? {
                GlobalResetFeed.parse(Data("<time id=\"\(field)\" datetime=\"\(date)\">".utf8), now: now)
            }
            try assertTrue(read("reset-since-abs", "2026-12-12T04:00:02.000Z") != nil)
            try assertTrue(read("home-banked-signal-time", "2026-12-12T04:00:02.000Z") == nil)
            try assertTrue(read("reset-since-abs", "2099-12-12T04:00:02Z") == nil)
            try assertTrue(read("reset-since-abs", "invalid") == nil)
        }
        failures += check("private group file survives restart, stale edits and damaged data are refused") {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let url = root.appendingPathComponent("groups.json")
            let store = DashboardStore(url: url)
            let old = store.book
            try store.save(book, replacing: old)
            try assertEqual(DashboardStore(url: url).book, book)
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            try assertEqual(attrs[.posixPermissions] as? Int, 0o600)
            try assertTrue((try? store.save(old, replacing: old)) == nil)
            try Data("bad".utf8).write(to: url)
            try assertTrue((try? store.save(old, replacing: book)) == nil)
            try assertEqual(try Data(contentsOf: url), Data("bad".utf8))
        }
        failures += check("legacy poll delay needs matching limits and Pro Max is a display label only") {
            try assertEqual(StatusExport.Account.tier("promax"), "Pro Max")
            let w = anchor.windows[0]
            var row = anchor
            row.windows = [w]
            let snapshot = UsageSnapshot(primary: .init(usedFraction: 0.78, resetAt: w.resetAt, kind: .fiveHour),
                                         plan: "max", fetchedAt: now.addingTimeInterval(-2))
            try assertTrue(DashboardReadings.matchesReport(row, snapshot: snapshot, date: now))
            row.windows[0].resetAt = now
            try assertTrue(!DashboardReadings.matchesReport(row, snapshot: snapshot, date: now))
        }
        failures += check("recent calls take precedence, increases age independently and future events stay quiet") {
            let later = now.addingTimeInterval(30)
            try assertEqual(DialActivity.signal(call: now, increase: later, at: now.addingTimeInterval(179)), .call)
            try assertEqual(DialActivity.signal(call: now, increase: later, at: now.addingTimeInterval(180)), .increase)
            try assertEqual(DialActivity.signal(call: now, increase: later, at: now.addingTimeInterval(210)), .quiet)
            try assertEqual(DialActivity.signal(call: later, increase: later, at: now), .quiet)
            let decoded = try UsageOverview.read(StatusExport.encode(sample))
            try assertEqual(decoded.accounts[1].lastIncreaseAt, now)
        }
        failures += check("unknown planning periods never suppress recent activity or authorize a recommendation") {
            var row = anchor
            row.windows.removeFirst()
            row.recentCallAt = now
            row.burn = 1.8
            try assertEqual(row.dashboardState(label: "wk", current: true, now: now).0, .incomplete)
            try assertEqual(row.dialBurn(current: true, now: now), 1.8)
            try assertEqual(row.dialBurn(current: false, now: now), 1.8)
            try assertEqual(row.dialBurn(current: true, now: now.addingTimeInterval(180)), 0)
            row.recentCallAt = nil
            try assertEqual(row.dialBurn(current: false, now: now), 0)
        }
        failures += check("auto trend requires three distinct readings, movement and an unbroken window") {
            let w = anchor.windows[1]
            let points = DashboardTrend.example(w, now: now)
            func rate(_ samples: [QuotaHistory.Sample], current: Bool = true) -> Double? {
                DashboardTrend(samples: samples, window: w, at: now, current: current, now: now).rate
            }
            try assertTrue(rate(points) != nil)
            try assertTrue(rate(points, current: false) == nil)
            try assertTrue(rate([points[0], points[0]]) == nil)
            try assertTrue(rate(points + [.init(at: now.addingTimeInterval(-150), used: 0.85)]) == nil)
            try assertTrue(rate(points.map { .init(at: $0.at, used: 0.46) }) == nil)
        }
        failures += check("session refreshes do not invent observations or bridge resets") {
            var session = DashboardSession()
            var source = sample
            for _ in 0...4 { session.update(source) }
            try assertEqual(session.readings[anchor.dashboardID]?["wk"]?.count, 1)
            source.accounts[0].lastSuccessAt = now.addingTimeInterval(150)
            session.update(source)
            try assertEqual(session.readings[anchor.dashboardID]?["wk"]?.count, 2)
            try assertTrue(session.allowsArchive(anchor, label: "wk"))
            source.accounts[0].windows[1].resetAt = now.addingTimeInterval(3600)
            session.update(source)
            try assertTrue(!session.allowsArchive(anchor, label: "wk"))
            try assertTrue(session.allowsArchive(anchor, label: "5h"))
            try assertEqual(session.readings[anchor.dashboardID]?["wk"]?.count, 1)
        }
        failures += check("legacy cache is read-only and gated on account, vendor and timestamp") {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let id = UUID()
            let account = Account(id: id, vendorID: "claude", label: "Lab", credentialRef: id.uuidString,
                                  sortIndex: 0, createdAt: now.addingTimeInterval(-86400))
            let folder = root.appendingPathComponent("accounts/" + id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try AccountsPersistence(fileURL: root.appendingPathComponent("accounts.json")).save([account])
            let snapshot = UsageSnapshot(primary: .init(usedFraction: 0.12, kind: .fiveHour), plan: "max", fetchedAt: now)
            try assertTrue(UsageOrchestrator.saveLastGood(snapshot, to: CredentialStore.lastGoodUsageURL(inDirectory: folder)))
            var report = StatusExport(generatedAt: now, accounts: [peer])
            report.accounts[0].id = id.short
            report.accounts[0].plan = nil
            let status = root.appendingPathComponent("status.json")
            try StatusExport.encode(report).write(to: status)
            try assertEqual(DashboardReadings.load(root: root)?.report.accounts[0].plan, "Max")
            report.accounts[0].lastSuccessAt = now.addingTimeInterval(-50)
            try StatusExport.encode(report).write(to: status)
            try assertTrue(DashboardReadings.load(root: root)?.report.accounts[0].plan == nil)
            report.accounts[0].lastSuccessAt = now
            report.accounts[0].vendor = "codex"
            let before = try StatusExport.encode(report)
            try before.write(to: status)
            try assertTrue(DashboardReadings.load(root: root)?.report.accounts[0].plan == nil)
            try assertEqual(try Data(contentsOf: status), before)
        }
        failures += check("history crosses a reset but never projects a previous period") {
            let w = anchor.windows[1]
            let boundary = now.addingTimeInterval(-600)
            let old = QuotaHistory.Sample(at: now.addingTimeInterval(-1200), used: 0.31, resetAt: boundary)
            let new = QuotaHistory.Sample(at: now.addingTimeInterval(-300), used: 0.44, resetAt: w.resetAt)
            let distant = QuotaHistory.Sample(at: now.addingTimeInterval(-86400), used: 0.22)
            let graph = DashboardHistory([distant,old,new], live: [new], window: w, latest: now, now: now, range: .week)
            try assertEqual(graph.samples.count, 4)
            try assertEqual(graph.resets, [boundary])
            try assertTrue(!DashboardHistory.connects(old,new))
            try assertTrue(!DashboardHistory.connects(distant,old))
            try assertTrue(DashboardTrend(samples: [old,new], window: w, at: now, current: true, now: now).rate == nil)
            let short = DashboardHistory([distant,old,new], live: [], window: w, latest: now, now: now, range: .hour)
            try assertEqual(short.samples.count, 3)
        }
        failures += check("legacy drops are not confirmed reset timestamps and missing hours remain blank") {
            let before = QuotaHistory.Sample(at: now.addingTimeInterval(-86400), used: 0.8)
            let after = QuotaHistory.Sample(at: now.addingTimeInterval(-85000), used: 0.01)
            let graph = DashboardHistory([before,after], live: [], window: anchor.windows[1], latest: nil, now: now, range: .month)
            try assertTrue(graph.resets.isEmpty)
            try assertEqual(graph.drops, [after.at])
            try assertTrue(!DashboardHistory.connects(before, after))
            try assertTrue(DashboardHistory(graph.samples, live: [], window: anchor.windows[1], latest: nil, now: now, range: .hour).samples.isEmpty)
        }
        failures += check("Claude mixed periods keep weekly peers but exclude weekly-only accounts from session totals") {
            var data = sample
            data.accounts[0].windows.removeFirst()
            data.accounts[0].claudeWeeklyOnly = true
            let row = data.accounts[0]
            try assertTrue(row.missingPair == nil)
            try assertEqual(row.displayPeriod("5h"), "wk")
            try assertEqual(row.displayPeriod("Fable"), "Fable")
            try assertEqual(plan(data).used, 55)
            try assertTrue(plan(data).entries.allSatisfy { $0.state == .ready })
            let short = DashboardPlan(book: book, export: data, anchor: peer, label: "5h", now: now)
            try assertEqual(short.entries.map(\.id), [peer.id])
            try assertEqual(short.used, 12)
            try assertEqual(row.dashboardState(label: "wk", current: false, now: now).0, .incomplete)
            try assertEqual(row.dashboardState(label: "5h", current: true, now: now).0, .incomplete)
        }
        failures += check("fresh weekly exhaustion remains visible without a short quota") {
            var row = anchor
            row.windows.removeFirst()
            try assertEqual(row.missingPair, "5h")
            row.windows[0].usedPercent = 100
            try assertEqual(row.dashboardState(label: "wk", current: true, now: now).0, .full)
            try assertEqual(row.dashboardState(label: "wk", current: false, now: now).0, .incomplete)
        }
        failures += check("time budget and exhaustion stop at reset and require a current reading") {
            let w = StatusExport.Window(label: "wk", usedPercent: 40, resetAt: now.addingTimeInterval(48 * 3600))
            let pace = DashboardPace(window: w, rate: 10, now: now, reliable: true)
            try assertEqual(pace.exhausts, now.addingTimeInterval(6 * 3600))
            try assertEqual(pace.budget, 30)
            try assertTrue(DashboardPace(window: w, rate: 1, now: now, reliable: true).exhausts == nil)
            try assertTrue(DashboardPace(window: w, rate: 10, now: now, reliable: false).budget == nil)
        }
        failures += check("account bins exclude unrelated dates, preserve unknown pricing and account boundaries") {
            let events = [0, -1800, -3500, -5000, 5000].map { offset in
                LocalUsageEvent(id: String(offset), date: now.addingTimeInterval(Double(offset)), model: "test",
                                tokens: .init(input: 13, cacheRead: 7), reportedDollars: offset == 0 ? nil : 1)
            }
            let graph = DashboardActivity(events: events, catalog: nil, now: now, range: .hour, since: now.addingTimeInterval(-2400))
            try assertEqual(graph.total.tokens, 40)
            try assertEqual(graph.total.usd, 1)
            try assertTrue(graph.total.unpriced)
            try assertEqual(graph.bins.count, 12)
            try assertEqual(graph.bins.last?.tokens, 20)
            var account = Account(id: UUID(), vendorID: "codex", label: "Lab", credentialRef: UUID().uuidString, sortIndex: 0, createdAt: now)
            let digest = DashboardActivity.match(account, "test")
            account.lastAuthenticatedAt = now.addingTimeInterval(1)
            try assertTrue(DashboardActivity.match(account, "test") != digest)
        }
        failures += check("drilldown reconciles every bin, excludes unverified events and compares adjacent windows") {
            for range in ChartRange.allCases {
                let step = range.seconds / Double(range.bins)
                let events = [0.0, -0.2, -1.5, -2.5, -3.5, 1].enumerated().map { i, offset in
                    LocalUsageEvent(id: String(i), date: now.addingTimeInterval(offset * step), model: i == 0 ? "A" : "B",
                                    tokens: .init(input: 2, output: 1, cacheWrite: 2, cacheRead: 5), reportedDollars: i == 3 ? nil : 1)
                }
                let a = DashboardActivity(events: events, catalog: nil, now: now, range: range, since: now.addingTimeInterval(-3 * step))
                let group = GroupActivity(members: [anchor.dashboardID: anchor.vendor],
                                          readings: [anchor.dashboardID: a, peer.dashboardID: a], at: now, range: range)
                func analyze(_ i: Int?) -> UsageAnalysis {
                    UsageAnalysis(data: group, rows: [anchor, peer], interval: i, money: false)
                }
                let overall = analyze(nil)
                try assertEqual(overall.lines.count, 2)
                try assertEqual(overall.lines.first?.volume.tokens.cacheRead, 15)
                try assertEqual(overall.total.tokens, 40)
                try assertEqual(overall.unpricedTokens, 10)
                let peak = UsageAnalysis.peak(group, money: true)
                try assertEqual(peak, range.bins - 1)
                try assertEqual(analyze(peak).change(money: true), 1)
                try assertEqual(analyze(peak).start, now.addingTimeInterval(-step))
                try assertEqual(analyze(peak).end, now)
                try assertEqual(analyze(range.bins - 2).change(money: false), 0)
                try assertTrue(analyze(range.bins - 2).change(money: true) == nil)
                try assertTrue(analyze(0).change(money: false) == nil && analyze(0).lines.isEmpty)
                for i in a.bins.indices {
                    try assertEqual(analyze(i).lines.reduce(Int64(0)) { $0 + $1.volume.tokens.total }, a.bins[i].tokens)
                }
            }
        }
        failures += check("increases require a comparable model on the same login, price gaps are never zero") {
            var alias = peer
            alias.label = anchor.label
            func graph(_ price: Double?, _ after: Double, _ count: Int64) -> DashboardActivity {
                let pair = [
                    LocalUsageEvent(id: "a", date: now.addingTimeInterval(-450), model: "M", tokens: .init(input: 1), reportedDollars: price),
                    LocalUsageEvent(id: "b", date: now, model: "M", tokens: .init(input: count), reportedDollars: after),
                    LocalUsageEvent(id: "c", date: now, model: "New", tokens: .init(input: 2), reportedDollars: 200)
                ]
                return DashboardActivity(events: pair, catalog: nil, now: now, range: .hour, since: .distantPast)
            }
            let group = GroupActivity(members: [anchor.dashboardID: anchor.vendor, alias.dashboardID: alias.vendor],
                                      readings: [anchor.dashboardID: graph(nil, 10, 15), alias.dashboardID: graph(1, 2, 3)],
                                      at: now, range: .hour)
            let report = UsageAnalysis(data: group, rows: [anchor, alias], interval: 11, money: true)
            try assertTrue(report.change(money: true) == nil)
            try assertEqual(report.largestIncrease(money: true)?.id.account, alias.dashboardID)
            try assertEqual(report.largestIncrease(money: true)?.model, "M")
            try assertEqual(report.largestIncrease(money: false)?.id.account, anchor.dashboardID)
            let csv = String(decoding: report.csv(example: false), as: UTF8.self)
            try assertTrue(csv.contains(anchor.label + " (1)") && csv.contains(anchor.label + " (2)"))
        }
        failures += check("drilldown keeps price gaps visible and exports only safe summary fields") {
            var row = anchor
            row.label = "  =example, \"name\""
            let events = (0..<90).map { i in
                LocalUsageEvent(id: "SECRET", date: now, model: "@model-\(i)", tokens: .init(input: 1))
            }
            let a = DashboardActivity(events: events, catalog: nil, now: now, range: .hour, since: .distantPast)
            let group = GroupActivity(members: [row.dashboardID: row.vendor, peer.dashboardID: peer.vendor],
                                      readings: [row.dashboardID: a], at: now, range: .hour)
            let report = UsageAnalysis(data: group, rows: [row, peer], interval: nil, money: true)
            try assertTrue(report.partial && report.lines.count <= 65 && report.total.usd == nil)
            try assertEqual(report.unpricedTokens, 90)
            try assertTrue(UsageAnalysis.peak(group, money: true) == nil)
            let text = String(decoding: report.csv(example: true), as: UTF8.self)
            try assertTrue(text.contains("'  =example, \"\"name\"\"") && text.contains("'@model-"))
            try assertTrue(text.contains("example,true") && text.contains(",,unpriced"))
            try assertTrue(!text.contains("SECRET") && !text.contains(row.id))
        }
        failures += check("group time buckets reconcile across providers and exclude accounts outside the filter") {
            for range in ChartRange.allCases {
                let shared = LocalUsageEvent(id: "one", date: now.addingTimeInterval(-5), model: "unknown",
                                             tokens: .init(input: 2, cacheRead: 7))
                var other = shared
                other.reportedDollars = 0.25
                other.date = now.addingTimeInterval(-range.seconds)
                let a = DashboardActivity(events: [shared], catalog: nil, now: now, range: range, since: .distantPast)
                let b = DashboardActivity(events: [other], catalog: nil, now: now, range: range, since: .distantPast)
                let group = GroupActivity(members: ["a": "claude", "b": "agy"], readings: ["a": a, "b": b, "outside": b],
                                          at: now, range: range)
                try assertTrue(!group.partial && group.combined.total.unpriced)
                try assertEqual(group.reporting, 2)
                try assertEqual(group.combined.bins.first?.usd, 0.25)
                try assertTrue(group.combined.bins.last?.usd == nil)
                try assertEqual(group.combined.bins.reduce(0) { $0 + $1.tokens }, 18)
                try assertEqual(group.services["agy"]?.total.tokens, 9)
                try assertEqual(group.combined.total.usd, 0.25)
            }
        }
        failures += check("missing data, wrong periods and unknown prices do not become zero dollar totals") {
            let old = DashboardActivity.example(now: now, range: .hour)
            let group = GroupActivity(members: ["a":"grok", "b":"codex"], readings: ["a":old], at: now, range: .week)
            try assertTrue(group.partial && !group.combined.total.hasData && group.combined.total.usd == nil)
            try assertEqual(group.reporting, 0)
            let empty = DashboardActivity(events: [], catalog: nil, now: now, range: .week, since: now)
            let quiet = GroupActivity(members: ["a":"grok"], readings: ["a":empty], at: now, range: .week)
            try assertTrue(!quiet.partial && quiet.reporting == 0 && quiet.combined.total.usd == nil)
        }
        failures += check("missing 5h permits only a conditional weekly estimate, blocked or stale readings do not") {
            var row = anchor
            row.windows.removeFirst()
            try assertTrue(row.weeklyOnlyForecast(label: "wk", current: true, now: now))
            try assertTrue(!row.weeklyOnlyForecast(label: "wk", current: false, now: now))
            try assertTrue(!row.weeklyOnlyForecast(label: "Fable", current: true, now: now))
            row.windows[0].blocked = true
            try assertTrue(!row.weeklyOnlyForecast(label: "wk", current: true, now: now))
        }
        failures += check("reauthentication isolates live series even with the same reset") {
            var session = DashboardSession()
            var account = Account(id: UUID(), vendorID: "claude", label: "Lab", credentialRef: UUID().uuidString, sortIndex: 0, createdAt: now)
            var source = sample
            session.update(source, accounts: [anchor.dashboardID: account])
            account.lastAuthenticatedAt = now.addingTimeInterval(120)
            source.accounts[0].lastSuccessAt = now.addingTimeInterval(300)
            session.update(source, accounts: [anchor.dashboardID: account])
            try assertEqual(session.readings[anchor.dashboardID]?["wk"]?.count, 1)
        }
        failures += check("forecast anchors to the measurement and pauses after overdue depletion") {
            let w = StatusExport.Window(label: "wk", usedPercent: 99, resetAt: now.addingTimeInterval(7200))
            let later = now.addingTimeInterval(30)
            let pace = DashboardPace(window: w, rate: 60, now: later, reliable: true, observedAt: now)
            try assertEqual(pace.exhausts, now.addingTimeInterval(60))
            try assertEqual(QuotaScenario(window: w, now: later, minutes: 20, rate: 60, observedAt: now).stop, 0.5)
            let old = DashboardPace(window: w, rate: 60, now: now.addingTimeInterval(240), reliable: true, observedAt: now)
            try assertTrue(old.awaitingReading && old.rate == nil && old.budget == nil)
        }
        return failures
    }
}
