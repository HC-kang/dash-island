import Foundation

/// Offline re-evaluation of the current policy, not a log of user decisions.
/// The historical account is the only eligible login. No inferred past groups.
enum ForecastAudit {
    typealias Sample = QuotaHistory.Sample
    typealias Row = StatusExport.Account

    static func scope(_ snapshot: UsageSnapshot, vendor: String?, unique: Bool) -> [String: [String]] {
        guard let vendor, snapshot.error == nil, snapshot.ordinaryUsageAllowed != false,
              snapshot.monthlyLookupFailed != true else { return [:] }
        let windows = snapshot.allWindows
        func usable(_ w: WindowUsage) -> Bool {
            w.isReported && w.cached != true && w.accessBlocked != true &&
            (0...1).contains(w.usedFraction) && (w.resetAt ?? .distantPast) > snapshot.fetchedAt &&
            windows.filter { $0.displayLabel == w.displayLabel }.count == 1
        }
        if vendor == "agy" {
            return Dictionary(uniqueKeysWithValues: windows.prefix(6).filter(usable).map { ($0.displayLabel, [$0.displayLabel]) })
        }
        let common = snapshot.ownWindows
        guard common.allSatisfy(usable), let anchor = common.first else { return [:] }
        let labels = common.map(\.displayLabel)
        if vendor == "grok" {
            guard Set(labels).isSubset(of: ["wk","mo"]) else { return [:] }
            return [anchor.displayLabel: labels]
        }
        guard unique, OrcaPreflight.services.contains(vendor),
              Set(snapshot.requiredCommonWindows(vendor: vendor)) == Set(common.map(\.kind)),
              labels.contains("wk") else { return [:] }
        var scopes = ["wk": labels]
        if vendor == "claude", windows.contains(where: { $0.displayLabel == "Fable" && usable($0) }) {
            scopes["Fable"] = labels + ["Fable"]
        }
        return scopes
    }

    enum Outcome: Equatable { case depleted, observed, unknown }

    /// No interpolation across a reset, change of plan, reversal, or missing bucket.
    /// Require use during the interval and a non-full reading at/after the deadline.
    static func outcome(_ log: QuotaHistory, row: Row, label: String, start: Date, minutes: Int) -> Outcome {
        let end = start.addingTimeInterval(Double(minutes) * 60)
        let windows = row.workWindows(label)
        var activity = false
        var covered = true
        guard !windows.isEmpty else { return .unknown }
        var depleted = false
        for w in windows {
            guard let list = log.samples[w.label], let first = list.firstIndex(where: { $0.at == start }),
                  let reset = list[first].resetAt, reset > end, let basis = list[first].basis,
                  let scope = log.samples[label]?.first(where: { $0.at == start })?.scope else { return .unknown }
            var previous = list[first]
            for point in list.dropFirst(first + 1) {
                guard point.at <= end.addingTimeInterval(QuotaHistory.bucket),
                      point.at > previous.at, point.at.timeIntervalSince(previous.at) <= 2 * QuotaHistory.bucket,
                      point.basis == basis, point.used >= previous.used, let next = point.resetAt,
                      DashboardTrend.sameReset(reset, next, vendor: row.vendor, label: w.label,
                                               observed: point.at, tolerance: row.vendor == "claude" ? 1 : 0),
                      w.label != label || point.scope == scope else { return .unknown }
                if point.at <= end && point.used > previous.used && (label != "Fable" || w.label == label) {
                    activity = true
                }
                previous = point
                if point.at <= end && point.used == 1 { depleted = true; break }
                if point.at >= end { break }
            }
            if previous.at < end || previous.used >= 1 { covered = false }
        }
        if depleted && activity { return .depleted }
        return covered && activity ? .observed : .unknown
    }

    struct Totals {
        var noEvidence = 0, held = 0, atRisk = 0, early = 0, observed = 0, unknown = 0
        var replayVeto = 0
        // Count distinct local days with an observed outcome. Many overlapping
        // forecasts on the same afternoon are not independent days of history.
        var weekdays = Set<Date>()
        var weekends = Set<Date>()

        mutating func record(_ outcome: Outcome, at date: Date, calendar: Calendar = .current) {
            switch outcome {
            case .depleted: early += 1
            case .observed: observed += 1
            case .unknown: unknown += 1; return
            }
            let day = calendar.startOfDay(for: date)
            if calendar.isDateInWeekend(date) { weekends.insert(day) }
            else { weekdays.insert(day) }
        }
    }

    static func evaluate(row: Row, log: QuotaHistory, minutes: Int, now: Date, fable: Bool = false) -> Totals {
        var totals = Totals()
        let since = now.addingTimeInterval(-7 * 86400)
        let book = DashboardBook()
        for (label, points) in log.samples where (label == "Fable") == fable {
            for point in points where point.at >= since && point.at <= now {
                guard let labels = point.scope, labels.contains(label),
                      Set(labels).count == labels.count else {
                    if label == "wk" || label == "Fable" || row.vendor == "agy" ||
                        (row.vendor == "grok" && log.samples["wk"] == nil) { totals.noEvidence += 1 }
                    continue
                }
                let at = point.at
                var history = QuotaHistory()
                var past = Row(id: row.id, label: "", vendor: row.vendor, health: "ok", windows: [],
                               lastSuccessAt: at, stale: false)
                for key in labels {
                    guard let list = log.samples[key], let i = list.firstIndex(where: { $0.at == at }),
                          let basis = list[i].basis, let reset = list[i].resetAt,
                          reset > at, (0..<1).contains(list[i].used) else { break }
                    past.windows.append(.init(label: key, usedPercent: IslandGlance.percent(list[i].used),
                                              resetAt: reset, limit: basis.limit))
                    past.plan = basis.tier
                    let prior = list[...i]
                    let cut = prior.lastIndex { $0.basis != basis }.map { $0 + 1 } ?? 0
                    history.samples[key] = Array(prior[cut...])
                }
                guard past.windows.count == labels.count else { totals.held += 1; continue }
                if !labels.contains("5h") {
                    past.claudeWeeklyOnly = row.vendor == "claude"
                    past.codexWeeklyOnly = row.vendor == "codex"
                }
                let fit = TaskFit.assess(past, label: label, now: at, minutes: minutes,
                                         history: history, session: .init(), example: false)
                if fit.atRisk { totals.atRisk += 1; continue }
                guard case .likely = fit else { totals.held += 1; continue }
                if OrcaPreflight.services.contains(row.vendor) {
                    let readings = DashboardReadings(report: .init(generatedAt: at, accounts: [past]),
                                                      history: [past.dashboardID: history])
                    let local = OrcaPreflight(readings: readings, links: [row.vendor:
                        .init(selected: past.dashboardID, available: [past.dashboardID])], checked: at)
                    let advice = local.advice(vendor: row.vendor, book: book, minutes: minutes,
                                              fable: label == "Fable", now: at)
                    if advice?.pick == nil { totals.replayVeto += 1; continue }
                }
                totals.record(outcome(log, row: past, label: label, start: at, minutes: minutes), at: at)
            }
        }
        return totals
    }
}
