import Foundation

enum TaskAllocationSuite {
    static func run() -> Int {
        var failures = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sample = UsageOverview.examples(at: now)
        let book = DashboardBook.demo(sample)
        var a = sample.accounts[0], b = sample.accounts[1]
        a.uniqueLogin = true
        b.uniqueLogin = true
        a.recentCallAt = nil
        b.lastIncreaseAt = nil
        for i in a.windows.indices {
            a.windows[i].resetAt = now.addingTimeInterval(7200)
            b.windows[i].resetAt = now.addingTimeInterval(5400)
            a.windows[i].usedPercent = 30
            b.windows[i].usedPercent = 30
        }
        a.windows[2].usedPercent = 100
        let samples: [QuotaHistory.Sample] = [0,1].map {
            .init(at: now.addingTimeInterval(Double($0 - 1) * 1200), used: 0.2 + Double($0) * 0.1,
                  resetAt: now.addingTimeInterval(7200))
        }
        let log = QuotaHistory(samples: ["wk": samples, "5h": samples, "Fable": samples])
        func lanes(_ rows: [StatusExport.Account], _ excluded: Set<String> = [], history: Bool = true) -> [TaskAllocation.Lane] {
            TaskAllocation(rows: rows, book: book, now: now, generated: now, minutes: 20,
                           history: history ? [a.dashboardID: log, b.dashboardID: log] : [:], matched: Set(rows.map(\.dashboardID)),
                           excluded: excluded).sections.flatMap(\.lanes)
        }
        failures += check("reset suggestions require headroom, an idle login and recent evidence") {
            var row = a
            row.windows = row.windows.filter { $0.label == "wk" }
            row.claudeWeeklyOnly = true
            row.plan = "Pro"
            let end = now.addingTimeInterval(7200)
            var history = QuotaHistory()
            func hint(active: Bool = false, until: Date? = end) -> ResetOpportunity? {
                ResetOpportunity.assess(row, label: "wk", history: history, minutes: 20, now: now,
                                        until: until, margin: nil, active: active, example: false)
            }
            try assertTrue(hint()?.repeated == false && hint(active: true) == nil && hint(until: nil) == nil)
            try assertEqual(hint()?.startBy, end.addingTimeInterval(-1201))
            let basis = QuotaHistory.Basis(tier: row.plan, limit: row.windows[0].limit)
            for week in [2, 1] {
                let reset = end.addingTimeInterval(-604800 * Double(week))
                history.samples["wk", default: []].append(.init(at: reset.addingTimeInterval(-200), used: 0.5, resetAt: reset, basis: basis))
                history.samples["wk", default: []].append(.init(at: reset.addingTimeInterval(200), used: 0.01, resetAt: reset.addingTimeInterval(604800), basis: basis))
            }
            try assertTrue(hint()?.repeated == true)
            row.plan = "Max"
            try assertTrue(hint()?.repeated == false)
            row.windows[0].usedPercent = 71
            try assertTrue(hint() == nil)
        }
        failures += check("expiring tickets must cover every blocker and precede recovery") {
            var row = a
            row.passes = [.init(scope: .fable, count: 1, expiry: now.addingTimeInterval(600))]
            try assertEqual(lanes([row])[1].expiry?.pass.scope, .fable)
            row.windows[0].usedPercent = 100
            try assertTrue(lanes([row])[1].expiry == nil)
            row.passes?[0].scope = .all
            try assertEqual(lanes([row])[1].expiry?.pass.scope, .all)
            var unknown = row
            unknown.windows.removeLast()
            var blocked = b
            blocked.windows[2].usedPercent = 100
            try assertTrue(lanes([unknown, blocked])[1].expiry == nil)
            row.passes?[0].expiry = now.addingTimeInterval(7200)
            try assertTrue(lanes([row])[1].expiry == nil)
        }
        failures += check("display order leads with supported tasks, preserves risks and groups refresh requests") {
            let model = sample.accounts[4]
            let candidate = TaskAllocation.Pick(row: model, window: model.windows[0], evidence: .pace,
                margin: nil, until: now.addingTimeInterval(3600), active: false, preservesFable: false,
                reset: now.addingTimeInterval(7200))
            let section = TaskAllocation.Section(id: "one", folder: nil, lanes: [
                .init(vendor: "claude", fable: false, pick: nil, hold: .risk(nil)),
                .init(vendor: "codex", fable: false, pick: nil, hold: .refresh),
                .init(vendor: "grok", fable: false, pick: nil, hold: .excluded),
                .init(vendor: "agy", fable: false, pick: candidate, hold: nil)
            ])
            try assertEqual(section.supported, 1)
            try assertEqual(section.displayLanes.map(\.vendor), ["agy", "claude", "grok"])
        }
        failures += check("allocation uses spent Fable for general work and protects the other login") {
            let plan = lanes([b,a])
            try assertEqual(plan.map { $0.pick?.row.id }, [a.id,b.id])
            try assertTrue(plan[0].pick?.preservesFable == true)
            try assertTrue(plan[1].pick?.margin?.conditional == true)
            try assertEqual(lanes([a])[1].hold, .full(now.addingTimeInterval(7200)))
        }
        failures += check("allocation solves a pair even if the only Fable choice ranks first for general work") {
            var other = a
            other.windows.removeLast()
            let plan = lanes([b,other])
            try assertEqual(plan.map { $0.pick?.row.id }, [a.id,b.id])
            let single = lanes([b,other], [other.dashboardID])
            try assertEqual(single[0].pick?.row.id, b.id)
            try assertEqual(single[1].hold, .shared)
        }
        failures += check("allocation never doubles an ambiguous login and separates ungrouped accounts") {
            var unknown = a
            unknown.uniqueLogin = nil
            try assertEqual(lanes([unknown,b]).compactMap(\.pick).count, 1)
            unknown.uniqueLogin = false
            try assertEqual(lanes([unknown])[0].hold, .duplicate)
            try assertEqual(lanes([a], [a.dashboardID])[0].hold, .excluded)
            let plan = TaskAllocation(rows: [a,b], book: DashboardBook(), now: now, generated: now,
                                      minutes: 20, history: [:], matched: [a.dashboardID,b.dashboardID])
            try assertEqual(plan.sections.count, 2)
            try assertTrue(plan.sections.allSatisfy { $0.folder == nil })
        }
        failures += check("allocation rejects expired readings, shared limits, resets and historical shortfalls") {
            var row = b
            row.stale = true
            try assertEqual(lanes([row])[0].hold, .refresh)
            row = b
            row.windows[0].cached = true
            try assertTrue(lanes([row]).compactMap(\.pick).isEmpty)
            row = b
            row.windows[1].usedPercent = 90
            try assertEqual(lanes([row])[0].hold, .risk(nil))
            row.windows[1].resetAt = now.addingTimeInterval(1200)
            try assertEqual(lanes([row])[0].hold, .reset(now.addingTimeInterval(1200)))
            try assertEqual(lanes([a], history: false)[0].pick?.evidence, .limits)
        }
        failures += check("allocation prefers an idle peer and keeps model-only quotas isolated") {
            var busy = a
            busy.recentCallAt = now
            var other = b
            other.windows.removeLast()
            try assertEqual(lanes([busy,other])[0].pick?.row.id, other.id)
            var model = sample.accounts[4]
            model.windows[0].usedPercent = 100
            try assertEqual(lanes([model])[0].pick?.window.label, model.windows[1].label)
        }
        failures += check("allocation requires matched logins and checks deadline again before copying") {
            let plan = TaskAllocation(rows: [a,b], book: book, now: now, generated: now,
                                      minutes: 20, history: [:], matched: [])
            try assertTrue(plan.sections.flatMap(\.lanes).allSatisfy { $0.hold == .refresh })
            let pick = TaskAllocation.Pick(row: a, window: a.windows[0], evidence: .pace, margin: nil,
                                            until: now.addingTimeInterval(1210), active: false, preservesFable: true,
                                            reset: now.addingTimeInterval(3600))
            try assertTrue(pick.valid(at: now, generated: now, minutes: 20))
            try assertTrue(!pick.valid(at: now.addingTimeInterval(10), generated: now, minutes: 20))
            try assertTrue(!pick.valid(at: now, generated: now.addingTimeInterval(-301), minutes: 20))
        }
        failures += check("switch the sole Claude slot to Fable without allocating it twice") {
            let plan = TaskAllocation(rows: [b], book: book, now: now, generated: now, minutes: 20,
                                      history: [b.dashboardID: log], matched: [b.dashboardID],
                                      preferFable: [book.profile(b).folder!.uuidString])
            let lanes = plan.sections.flatMap(\.lanes)
            try assertEqual(lanes[0].hold, .shared)
            try assertEqual(lanes[1].pick?.row.id, b.id)
        }
        return failures
    }
}
