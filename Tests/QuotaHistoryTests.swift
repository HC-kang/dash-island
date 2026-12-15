import Foundation

enum QuotaHistorySuite {
    static func run() -> Int {
        print("QuotaHistory")
        var f = 0
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        f += check("keeps at most one sample per 15 minutes per window (latest wins)") {
            var h = QuotaHistory()
            h.record(window: "5h", used: 0.10, at: t0)
            h.record(window: "5h", used: 0.12, at: t0.addingTimeInterval(300))
            h.record(window: "5h", used: 0.20, at: t0.addingTimeInterval(16 * 60))
            try assertEqual(h.samples["5h"]?.map(\.used), [0.12, 0.20])
        }
        f += check("keeps 30 days and drops samples older than 31 days") {
            var h = QuotaHistory()
            h.record(window: "wk", used: 0.5, at: t0)
            h.record(window: "wk", used: 0.6, at: t0.addingTimeInterval(30 * 86_400))
            try assertEqual(h.samples["wk"]?.count, 2)
            h.record(window: "wk", used: 0.7, at: t0.addingTimeInterval(62 * 86_400))
            try assertEqual(h.samples["wk"]?.count, 1)
        }
        f += check("series returns the last 7 days in time order") {
            var h = QuotaHistory()
            for day in 0..<9 { h.record(window: "wk", used: Double(day) / 10, at: t0.addingTimeInterval(Double(day) * 86_400)) }
            let now = t0.addingTimeInterval(8 * 86_400)
            let s = h.series(window: "wk", days: 7, now: now)
            try assertEqual(s.first?.used, 0.1)
            try assertEqual(s.last?.used, 0.8)
            try assertEqual(s.count, 8)  // day 1 ... day 8 inclusive at the 7-day edge
        }
        f += check("round-trips as JSON") {
            var h = QuotaHistory()
            h.record(window: "5h", used: 0.3, at: t0)
            let data = try JSONEncoder().encode(h)
            try assertEqual(try JSONDecoder().decode(QuotaHistory.self, from: data), h)
        }
        f += check("nearest sample: closest within tolerance, gap reads as none") {
            let samples = [QuotaHistory.Sample(at: t0, used: 0.1),
                           QuotaHistory.Sample(at: t0.addingTimeInterval(900), used: 0.2),
                           QuotaHistory.Sample(at: t0.addingTimeInterval(7200), used: 0.5)]
            try assertEqual(QuotaHistory.nearest(samples, to: t0.addingTimeInterval(700))?.used ?? -1, 0.2, accuracy: 1e-9)
            try assertEqual(QuotaHistory.nearest(samples, to: t0.addingTimeInterval(7000))?.used ?? -1, 0.5, accuracy: 1e-9)
            // 45 minutes from both neighbours: beyond the 30-minute tolerance.
            try assertTrue(QuotaHistory.nearest(samples, to: t0.addingTimeInterval(900 + 2700)) == nil)
            try assertTrue(QuotaHistory.nearest([], to: t0) == nil)
        }
        f += check("bucket updates keep the actual time and split on an early reset") {
            var h = QuotaHistory()
            let reset = t0.addingTimeInterval(500)
            h.record(window: "wk", used: 0.5, at: t0, resetAt: reset)
            h.record(window: "wk", used: 0.6, at: t0.addingTimeInterval(100), resetAt: reset)
            h.record(window: "wk", used: 0.1, at: t0.addingTimeInterval(200), resetAt: reset)
            try assertEqual(h.samples["wk"]?.count, 2)
            try assertEqual(h.samples["wk"]?.first?.at, t0.addingTimeInterval(100))
        }
        f += check("Claude jitter coalesces, real resets split and scope survives disk roundtrip") {
            var h = QuotaHistory()
            for i in [0,1,2] {
                h.record(window: "wk", used: 0.4, at: t0.addingTimeInterval(Double(i)*60),
                         resetAt: t0.addingTimeInterval(i == 2 ? 5000 : 3600 + Double(i)*0.8),
                         scope: ["wk"], vendor: "claude")
            }
            let result = try JSONDecoder().decode(QuotaHistory.self, from: JSONEncoder().encode(h))
            try assertEqual(result.samples["wk"]?.count, 2)
            try assertEqual(result.samples["wk"]?.first?.scope, ["wk"])
        }
        f += check("Common usage alone never validates a Fable prediction") {
            let week = t0.addingTimeInterval(50000)
            let row = StatusExport.Account(id:"sample", label:"Demo", vendor:"claude", health:"ok",
                windows:["wk","Fable"].map { .init(label:$0, usedPercent:20, resetAt:week) },
                lastSuccessAt:t0, stale:false, claudeWeeklyOnly:true)
            var h = QuotaHistory()
            for label in ["wk","Fable"] {
                for minute in [0,15,30] {
                    h.record(window:label, used:label == "wk" && minute > 0 ? 0.21 : 0.2,
                        at:t0.addingTimeInterval(Double(minute)*60), resetAt:week,
                        basis: .init(tier:"Max", limit:nil), scope:label == "wk" ? ["wk"] : ["wk","Fable"])
                }
            }
            try assertEqual(ForecastAudit.outcome(h,row:row,label:"Fable",start:t0,minutes:20), .unknown)
            try assertEqual(ForecastAudit.outcome(h,row:row,label:"wk",start:t0,minutes:20), .observed)
        }
        return f
    }
}
