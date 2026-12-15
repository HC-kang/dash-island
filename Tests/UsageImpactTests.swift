import Foundation

enum UsageImpactSuite {
    static func run() -> Int {
        var failures = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ref = SessionUsage.Reference(session: 4, directory: 2, project: "=folder", providerSession: UUID())
        let key = SessionUsage.Key(ref: ref, member: "private")
        func feed(_ review: inout InputReview, age: Double, count: Int = 6, span: Double = 120,
                  session: SessionUsage.Key? = nil, model: String = "private-model", input: Int64 = 64_000,
                  output: Int64 = 512, cached: Int64 = 0, price: Double? = 1, duration: Double = 1800) {
            for i in 0..<count {
                let event = LocalUsageEvent(id: "private-event", date: now.addingTimeInterval(-age - Double(i) * span / Double(max(count-1,1))),
                                            model: model, tokens: .init(input: input, output: output, cacheRead: cached))
                review.record(session ?? key, member: session?.member ?? key.member, event: event, cost: price,
                              start: now.addingTimeInterval(-duration), end: now)
            }
        }
        failures += check("historical evidence keeps fixed calendar windows and excludes partial edges") {
            let anchor = Date(timeIntervalSince1970: 1_800_000_000)
            for shift: Double in [0, 120, 899] {
                var review = InputReview(completedOnly: true)
                let end = anchor.addingTimeInterval(shift)
                let start = anchor.addingTimeInterval(-2699)
                for i in [-2, -1, 0, 1] {
                    for j in 0..<6 {
                        let date = anchor.addingTimeInterval(Double((i - 1) * 900 + j * 30))
                        let event = LocalUsageEvent(id: "", date: date, model: "m", tokens: .init(input: 80000))
                        review.record(key, member: key.member, event: event, cost: 1, start: start, end: end)
                    }
                }
                review.finish(end: end, incomplete: [])
                try assertEqual(review.findings.map(\.end), [anchor, anchor.addingTimeInterval(-900)])
                try assertEqual(review.findings.last?.next?.all.records, 6)
            }
        }
        failures += check("large inputs need repeated short responses over at least two minutes, with six qualifying calls") {
            var review = InputReview()
            feed(&review, age: 0, input: 0, cached: 64_000)
            feed(&review, age: 0, count: 4, input: 50)
            review.finish(end: now, incomplete: [])
            try assertEqual(review.findings.count, 1)
            try assertEqual(review.findings.first?.cached, 384_000)
            try assertEqual(review.findings.first?.window.large.records, 6)
            try assertEqual(review.findings.first?.window.all.records, 10)
            try assertTrue(review.findings.first?.next == nil)
            for index in 0...6 {
                var other = InputReview()
                feed(&other, age: 0, count: index == 0 ? 5 : 6, span: index == 1 ? 119 : 120,
                     input: index == 2 ? 63999 : 64000, output: index == 3 ? 513 : 512, duration: index == 4 ? 899 : 1800)
                if index == 5 { feed(&other, age: 0, count: 5, input: 20) }
                other.finish(end: now, incomplete: index == 6 ? ["private"] : [])
                try assertTrue(other.findings.isEmpty)
            }
        }
        failures += check("input changes compare adjacent supported windows for the same login, session and model only") {
            for index in 0...6 {
                var review = InputReview()
                feed(&review, age: 1100)
                let peer = SessionUsage.Key(ref: .init(session: 5, directory: 2, project: "=folder"), member: "private")
                let other = SessionUsage.Key(ref: ref, member: "other")
                feed(&review, age: 20, count: index == 1 ? 5 : 6, session: index == 2 ? peer : index == 3 ? other : key,
                     model: index == 4 ? "another" : "private-model", input: 32000, output: 256, price: index == 5 ? nil : 0.25)
                if index == 6 {
                    review.record(nil, member: key.member, event: .init(id: "", date: now, model: "x", tokens: .init(input: 1)),
                                  cost: nil, start: now.addingTimeInterval(-1800), end: now)
                }
                review.finish(end: now, incomplete: [])
                let f = review.findings.first
                try assertTrue(f != nil)
                try assertEqual(f?.tokenChange, index == 0 || index == 5 ? -0.5 : nil)
                try assertEqual(f?.costChange, index == 0 ? -0.75 : nil)
            }
        }
        failures += check("comparison CSV keeps actual increases, excludes identities, distinguishes unknown prices and quotes formula-like names") {
            var review = InputReview()
            feed(&review, age: 1100, price: nil)
            feed(&review, age: 5, input: 128_000)
            review.finish(end: now, incomplete: [])
            try assertTrue((review.findings.last?.tokenChange ?? 0) > 0)
            let project = SessionUsage.Project(id: 2, name: "=folder", sessions: [], numbers: [key:1], total: .init())
            let text = String(decoding: review.csv(projects: [project], example: true, partial: true), as: UTF8.self)
            try assertTrue(text.contains("example,true,\"'=folder\",1,1,"))
            try assertTrue(!text.contains("private") && !text.contains(ref.providerSession!.uuidString))
            let lines = text.components(separatedBy: "\r\n").filter { !$0.isEmpty }
            try assertTrue(lines.count == 3 && lines.allSatisfy { $0.components(separatedBy: ",").count == 22 })
            try assertTrue(lines.last?.hasSuffix(",") == true)
        }
        failures += check("exceeding the input review bound suppresses partial findings") {
            var review = InputReview()
            feed(&review, age: 0)
            for n in 0..<8192 { feed(&review, age: 0, count: 1, model: String(n)) }
            review.finish(end: now, incomplete: [])
            try assertTrue(review.limited && review.findings.isEmpty)
        }

        failures += check("a session rejected at the 1024-entry bound cannot create a comparison absent from CSV") {
            var report = SessionUsage(available: true)
            for i in 0..<1024 {
                report.record(.init(session: i, directory: 1, project: "x"), member: "a",
                              event: .init(id: "", date: now, model: "m", tokens: .init(input: 1)), cost: 0, index: 0)
            }
            for i in 0..<6 {
                report.record(ref, member: key.member,
                              event: .init(id: "", date: now.addingTimeInterval(-Double(i * 30)), model: "m",
                                           tokens: .init(input: 100000)), cost: 1, index: 0,
                              review: DateInterval(start: now.addingTimeInterval(-1800), end: now))
            }
            report.inputs.finish(end: now, incomplete: [])
            try assertTrue(report.inputs.findings.isEmpty)
            try assertEqual(report.unlinked.tokens, 600000)
        }
        let week: Double = 604800
        let end = now.addingTimeInterval(-86400)
        func member(_ name: String, _ used: Int = 10) -> StatusExport.Account {
            .init(id: name, label: name, vendor: "codex", health: "ok", windows: [
                .init(label: "wk", usedPercent: used, resetAt: end.addingTimeInterval(week), limit: 500)
            ], lastSuccessAt: now, stale: false, plan: "Pro", codexWeeklyOnly: true, uniqueLogin: true)
        }
        func log(_ used: Double, spacing: Double = 604800, tier: String = "Pro") -> QuotaHistory {
            var history = QuotaHistory()
            for t in [end.addingTimeInterval(-spacing),end] {
                for offset: Double in [-120,120] {
                    history.record(window: "wk", used: offset < 0 ? used : 0,
                                   at: t.addingTimeInterval(offset), resetAt: offset < 0 ? t : t.addingTimeInterval(week),
                                   basis: .init(tier: tier, limit: 500))
                }
            }
            return history
        }
        let a = member("a"), b = member("b", 60)
        let book = DashboardBook.demo(.init(generatedAt: now, accounts: [a,b]))
        func renewal(_ row: StatusExport.Account, _ history: QuotaHistory) -> SubscriptionReview.Renewal {
            .init(row: row, archive: history, now: now, example: false)
        }
        failures += check("renewal review vetoes missing weeks, tier changes, stale status, duplicate logins and other quota pressure") {
            func flag(_ row: StatusExport.Account, _ history: QuotaHistory) -> Bool {
                renewal(row, history).review(now: now, generated: now, book: book, example: false)
            }
            try assertTrue(flag(a,log(0.29)))
            try assertTrue(!flag(a,log(0.30)) && !flag(a,log(0.1,tier:"Plus")))
            try assertTrue(!flag(a,log(0.2,spacing:2*week)))
            var row = a
            row.uniqueLogin = nil
            try assertTrue(!flag(row,log(0.2)))
            row = a
            row.stale = true
            try assertTrue(!flag(row,log(0.2)))
            row = member("a",30)
            try assertTrue(!flag(row,log(0.1)))
            var pressure = log(0.1)
            pressure.record(window: "5h", used: 0.8, at: now)
            try assertTrue(!flag(a,pressure))
        }
        failures += check("renewal countdown counts only consecutive resets matching the current week") {
            func status(_ row: StatusExport.Account, _ archive: QuotaHistory) -> SubscriptionReview.Renewal.Check {
                renewal(row, archive).check(now: now, generated: now, book: book, example: false)
            }
            var h = log(0.1)
            try assertEqual(status(a, h), .ready)
            h.samples["wk"]?.removeFirst(2)
            try assertEqual(status(a, h), .collecting(end.addingTimeInterval(week)))
            try assertEqual(status(a, .init()), .collecting(end.addingTimeInterval(2*week)))
            try assertEqual(status(a, log(0.1,spacing:2*week)), .gap)
            try assertEqual(renewal(a, log(0.1,spacing:2*week)).weeks, 1)
            try assertEqual(status(member("a",80), h), .pressure)
            var row = a
            row.stale = true
            try assertEqual(status(row, h), .readings)
            row = a
            row.uniqueLogin = nil
            try assertEqual(status(row, h), .login)
            row = a
            row.plan = "Team"
            try assertEqual(status(row, h), .excluded)
            row.plan = nil
            try assertEqual(status(row, h), .plan)
        }
        failures += check("bucket compression preserves the first post-reset reading at the 24-hour cutoff") {
            var h = QuotaHistory()
            let reset = now.addingTimeInterval(-87000)
            h.record(window: "wk", used: 0.15, at: reset.addingTimeInterval(-60), resetAt: reset)
            for offset in [-660.0, 0.0] {
                h.record(window: "wk", used: 0.02, at: now.addingTimeInterval(offset), resetAt: reset.addingTimeInterval(week))
            }
            var samples = h.samples["wk"]!
            try assertEqual(samples.count, 2)
            try assertEqual(SubscriptionReview(samples: samples, now: now).cycles.count, 1)
            samples[1].bucketStart = nil
            try assertTrue(SubscriptionReview(samples: samples, now: now).cycles.isEmpty)
        }
        failures += check("single-subscription scenario requires a matched pair and 20 percent headroom including this week") {
            func peak(_ peer: StatusExport.Account, _ other: Double, _ groups: DashboardBook) -> Int? {
                SubscriptionReview.pair([renewal(a,log(0.2)),renewal(peer,log(other))], now: now, generated: now, book: groups)?.peak
            }
            try assertEqual(peak(b,0.6,book),80)
            try assertEqual(peak(b,0.61,book),nil)
            try assertEqual(peak(member("b",71),0.6,book),nil)
            try assertEqual(peak(member("b",70),0.6,book),nil)
            try assertEqual(peak(member("b",69),0.6,book),80)
            var peer = b
            peer.windows[0].limit = nil
            try assertEqual(peak(peer,0.6,book),nil)
            var separate = book
            separate.profiles[b.dashboardID]?.folder = book.folders.last!.id
            try assertEqual(peak(b,0.6,separate),nil)
        }
        return failures
    }
}
