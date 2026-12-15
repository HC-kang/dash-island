import Foundation

enum ReplaySuite {
    static func run() -> Int {
        var failures = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sample = UsageOverview.examples(at: now)
        let anchor = sample.accounts[0]
        let book = DashboardBook.demo(sample)
        func point(_ ago: Int, _ used: Double, reset: Int = 30) -> QuotaHistory.Sample {
            .init(at: now.addingTimeInterval(-Double(ago * 60)), used: used,
                  resetAt: now.addingTimeInterval(Double(reset * 60)))
        }
        func peak(_ samples: [QuotaHistory.Sample], _ duration: Int = 20) -> Int? {
            QuotaReplay.peak(samples, vendor: "claude", label: "wk", now: now, minutes: duration)?.points
        }
        failures += check("replay measures the largest recorded rise, excludes flat and short spans") {
            try assertEqual(peak([point(45,0.1),point(30,0.13),point(15,0.25),point(0,0.26)]), 12)
            try assertEqual(peak([point(20,0.1),point(0,0.104)]), 1)
            try assertTrue(peak([point(14,0),point(0,1)]) == nil)
            try assertTrue(peak([point(20,0.3),point(0,0.3)]) == nil)
            try assertTrue(peak([point(25,0),point(0,1)]) == nil)
            try assertTrue(peak([point(90,0),point(0,1)], 90) == nil)
        }
        failures += check("Claude countdown jitter preserves a peak without crossing a changed reset") {
            let first = point(20,0.1)
            var last = point(0,0.2)
            last.resetAt = first.resetAt?.addingTimeInterval(0.14)
            try assertEqual(peak([first,last]), 10)
            last.resetAt = first.resetAt?.addingTimeInterval(1.1)
            try assertTrue(peak([first,last]) == nil)
        }
        failures += check("replay splits at resets, missing boundaries, corrections, future and old samples") {
            try assertTrue(peak([point(20,0),point(0,1,reset:31)]) == nil)
            var missing = point(10,0.4)
            missing.resetAt = nil
            try assertTrue(peak([point(20,0),missing,point(0,1)]) == nil)
            try assertTrue(peak([point(20,0.5),point(10,0.2),point(0,1)]) == nil)
            try assertTrue(peak([point(20,0),point(0,1,reset:0)]) == nil)
            try assertTrue(peak([point(15,0),point(-1,1)]) == nil)
            try assertTrue(peak([point(10100,0),point(10080,1)]) == nil)
        }
        failures += check("replay requires fresh paired limits, respects weekly-only, Fable, reset and stale snapshots") {
            var row = anchor
            var log = QuotaHistory(samples: ["wk": [point(20,0),point(0,0.4)]])
            func assess(_ name: String = "wk", age: TimeInterval = 0) -> QuotaReplay {
                QuotaReplay.assess(row, label: name, minutes: 20, now: now, generated: now.addingTimeInterval(-age), history: log)
            }
            try assertEqual(assess(), .missing("5h"))
            try assertEqual(assess("Fable"), .full("Fable"))
            log.samples["5h"] = [point(20,0),point(0,0.25)]
            guard case .measured(let margin) = assess() else { try assertTrue(false); return }
            try assertEqual(margin.remaining, -3)
            try assertTrue(margin.conditional)
            for i in [0, 1] { log.samples["5h"]?[i].basis = .init(tier: row.plan, limit: nil) }
            guard case .measured(let mixed) = assess() else { try assertTrue(false); return }
            try assertTrue(mixed.conditional && !mixed.peak.conditional)
            try assertEqual(margin.window.label, "5h")
            try assertEqual(assess(age: 301), .refresh)
            row.windows.removeFirst()
            try assertEqual(assess(), .refresh)
            row.claudeWeeklyOnly = true
            guard case .measured(let wk) = assess() else { try assertTrue(false); return }
            try assertEqual(wk.remaining, 14)
            let reset = now.addingTimeInterval(1200)
            row.windows[0].resetAt = reset
            try assertEqual(assess(), .reset(reset))
            row.windows[0].cached = true
            try assertEqual(assess(), .refresh)
        }
        failures += check("observed tier and quota changes split buckets and invalidate older peaks even on return") {
            let w = anchor.windows[1]
            let a = QuotaHistory.Basis(tier: anchor.plan, limit: w.limit)
            var h = QuotaHistory()
            func add(_ age: Int, _ basis: QuotaHistory.Basis?) {
                h.record(window: w.label, used: 0.1, at: now.addingTimeInterval(-Double(age * 60)),
                         resetAt: w.resetAt, basis: basis)
            }
            add(30, nil)
            add(20, a)
            try assertEqual(h.comparable(anchor, window: w, allowLegacy: true).count, 2)
            try assertEqual(h.comparable(anchor, window: w, allowLegacy: false).count, 1)
            add(15, .init(tier: "Pro", limit: w.limit))
            try assertTrue(h.comparable(anchor, window: w, allowLegacy: true).isEmpty)
            add(10, a)
            try assertEqual(h.comparable(anchor, window: w, allowLegacy: true).count, 1)
            add(5, .init(tier: a.tier, limit: 500))
            add(0, a)
            let copy = try JSONDecoder().decode(QuotaHistory.self, from: JSONEncoder().encode(h))
            try assertEqual(copy.samples["wk"]?.count, 6)
            try assertEqual(copy.comparable(anchor, window: w, allowLegacy: true).count, 1)
        }
        failures += check("weekly scenarios require one known tier, group, service and consistent absolute limits") {
            var peer = sample.accounts[1]
            func match(_ b: DashboardBook) -> Bool { SubscriptionReview.comparable([anchor, peer], book: b) }
            try assertTrue(!match(book))
            peer.plan = anchor.plan
            try assertTrue(!match(book))
            peer.windows[1].limit = anchor.windows[1].limit
            try assertTrue(match(book))
            peer.uniqueLogin = false
            try assertTrue(!match(book))
            peer.uniqueLogin = true
            try assertTrue(match(book))
            var conflict = book
            conflict.profiles[peer.dashboardID]?.tier = "Pro"
            conflict.profiles[anchor.dashboardID]?.tier = "Pro"
            try assertTrue(!match(conflict))
            var split = book
            split.profiles[peer.dashboardID]?.folder = split.folders[0].id
            try assertTrue(!match(split))
            peer.plan = nil
            try assertTrue(!match(book))
            try assertTrue(!SubscriptionReview.comparable([anchor,anchor], book: book))
        }
        func spike(_ values: [Int], money: Bool = false, missing: Int? = nil,
                   other: Bool = false, warning: Bool = false) -> UsageAnalysis.Surge? {
            var events = [LocalUsageEvent]()
            for (index, value) in values.enumerated() {
                let time = now.addingTimeInterval(-Double(23 - index) * 3600 - 50)
                events.append(.init(id: String(index), date: time, model: other && index == 5 ? "B" : "A",
                                    tokens: .init(input: Int64(value * 100_000)),
                                    reportedDollars: missing == index ? nil : Double(value)))
            }
            let data = DashboardActivity(events: events, catalog: nil, now: now, range: .day,
                                         since: .distantPast, notice: warning ? "Gap" : nil)
            let group = GroupActivity(members: ["a":"claude"], readings: ["a":data], at: now, range: .day)
            return UsageAnalysis.surge(group, money: money)
        }
        failures += check("surge compares only prior active intervals of a single verified stream") {
            let s = spike([1,1,2,1,1,8,3])
            try assertEqual(s?.index, 5)
            try assertEqual(s?.count, 5)
            try assertEqual(s?.baseline, 100_000)
            try assertEqual(s?.observed, 800_000)
            try assertTrue(spike([1,1,1,1,9]) == nil)
            try assertTrue(spike([1,1,1,1,1,9], other:true) == nil)
            try assertTrue(spike([1,1,1,1,1,9], warning:true) == nil)
            try assertTrue(spike([1,1,5,9,9,11]) == nil)
            try assertTrue(spike([0,1,1,1,1,9]) == nil)
        }
        failures += check("price gaps cannot trigger cost warnings or depress the cost median") {
            let values = [1,1,1,1,1,9]
            try assertEqual(spike(values, money:true)?.delta, 8)
            try assertTrue(spike(values, money:true, missing:5) == nil)
            try assertTrue(spike(values, money:true, missing:2) == nil)
            try assertEqual(spike(values, missing:5)?.index,5)
        }
        return failures
    }
}
