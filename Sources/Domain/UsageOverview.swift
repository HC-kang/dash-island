import Foundation

/// Read-only usage data, without provider credentials.
enum UsageOverview {
    static let services = ["claude", "codex", "grok", "agy"]

    static func name(_ service: String) -> String {
        switch service {
        case "agy": return "Antigravity"
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "grok": return "Grok"
        default: return service
        }
    }

    static func read(_ data: Data) throws -> StatusExport {
        let result = try JSONDecoder.iso8601.decode(StatusExport.self, from: data)
        let rows = result.accounts
        guard result.version == 1, rows.count <= 20, Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ !$0.id.isEmpty && services.contains($0.vendor) &&
                  $0.windows.allSatisfy { !$0.label.isEmpty && (0...100).contains($0.usedPercent) } })
        else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    static func examples(at now: Date) -> StatusExport {
        func row(_ service: String, _ name: String, _ values: [(String,Int,Int)]) -> StatusExport.Account {
            .init(id: "example-" + service, label: name, vendor: service, health: "ok",
                  windows: values.map { .init(label: $0.0, usedPercent: $0.1,
                                              resetAt: now.addingTimeInterval(Double($0.2 * 60))) },
                  lastSuccessAt: now, stale: false,
                  plan: ["claude":"Max 5x","codex":"Pro","grok":"SuperGrok","agy":"Ultra"][service])
        }
        var studio = row("claude", "Studio", [("5h", 78, 160), ("wk", 46, 3020), ("Fable", 100, 3020)])
        studio.windows[1].limit = 300
        studio.burn = 1.85
        studio.recentCallAt = now
        studio.passes = [
            ResetPass(scope: .fable, count: 1, expiry: now.addingTimeInterval(86400)),
            ResetPass(scope: .all, count: 2, expiry: now.addingTimeInterval(345600))
        ]
        var lab = row("claude", "Lab", [("5h", 12, 65), ("wk", 82, 510), ("Fable", 35, 510)])
        lab.id += "-lab"
        lab.plan = "Pro"
        lab.windows[1].limit = 100
        lab.burn = 0.78
        lab.lastIncreaseAt = now
        return .init(generatedAt: now, accounts: [
            studio, lab,
            row("codex", "Personal", [("5h", 8, 100), ("wk", 100, 7200)]),
            row("grok", "Research", [("wk", 38, 4100), ("mo", 67, 18400)]),
            row("agy", "Design", [("Gemini Pro", 92, 45), ("Gemini Flash", 23, 230)])
        ])
    }
}

extension StatusExport {
    /// Accounts in `scope` whose reading is current.
    func freshCount(in scope: Set<String>, at now: Date = Date()) -> Int {
        accounts.filter { scope.contains($0.dashboardID) && $0.current(at: now, generated: generatedAt) }.count
    }
}

extension StatusExport.Account {
    var peak: StatusExport.Window? { windows.max { $0.usedPercent < $1.usedPercent } }

    /// The old writer sometimes omitted stale after a failed poll. Recheck
    /// health and timestamps independently when displaying its output.
    func current(at now: Date, generated: Date) -> Bool {
        guard accessDenied != true, !stale, health == "ok", let date = lastSuccessAt, !windows.isEmpty else { return false }
        return [date, generated].allSatisfy { WorkForecast.isFresh($0, at: now) }
    }
}

/// Extrapolate the selected window only, up to its next reset.
struct QuotaScenario {
    let baseline: Int
    let minutes: Int
    let rate: Double
    let resetMinutes: Double?
    let stop: Double
    let reachesLimit: Bool
    let endPercent: Double

    init(window: StatusExport.Window, now: Date, minutes: Int, rate: Double, observedAt: Date? = nil) {
        baseline = window.usedPercent
        self.minutes = minutes
        self.rate = rate
        let reset = window.resetAt.map { max(0, $0.timeIntervalSince(now) / 60) }
        resetMinutes = reset
        let lag = max(0, now.timeIntervalSince(observedAt ?? now) / 60)
        let toFull = baseline == 100 ? 0 : (rate > 0 ? max(0, Double(100 - baseline) * 60 / rate - lag) : .infinity)
        let boundary = reset ?? .infinity
        reachesLimit = toFull <= Double(minutes) && toFull < boundary
        stop = min(Double(minutes), toFull, boundary)
        endPercent = min(100, Double(baseline) + (stop + lag) * rate / 60)
    }

    var resetsDuringTask: Bool { (resetMinutes ?? .infinity) <= Double(minutes) }
    var gap: Int {
        guard reachesLimit, let resetMinutes else { return 0 }
        return max(0, Int((min(Double(minutes), resetMinutes) - stop).rounded()))
    }
}
