import Foundation

struct OrcaPreflight: Sendable {
    static let services = ["claude", "codex"]
    struct Link: Sendable {
        let selected: String
        let available: Set<String>
    }
    let readings: DashboardReadings
    let links: [String: Link]
    let checked: Date
    struct Activity: Sendable, Equatable {
        var working = 0
        var waiting = 0
    }
    var activity: [String: Activity]? = nil

    /// Retain the host selection only for the original login. Live limits
    /// replace the snapshot even when no recent calls have been captured.
    func replacingLimits(_ report: StatusExport, accounts: [Account], now: Date) -> Self? {
        guard (0...WorkForecast.maxAge).contains(now.timeIntervalSince(checked)),
              Set(report.accounts.map(\.id)).count == report.accounts.count else { return nil }
        var latest = readings
        let visible = Set(report.accounts.map(\.dashboardID))
        // AccountsPersistence writes ISO 8601 to whole seconds. Live logins keep fractions.
        func epoch(_ date: Date?) -> Int64? { date.map { Int64($0.timeIntervalSince1970) } }
        let valid = links.filter { _, link in
            link.available.allSatisfy { key in
                guard visible.contains(key), let expected = readings.accounts[key],
                      let actual = accounts.first(where: { $0.id == expected.id }) else { return false }
                return actual.credentialRef == expected.credentialRef &&
                    epoch(actual.lastAuthenticatedAt) == epoch(expected.lastAuthenticatedAt) &&
                    epoch(actual.createdAt) == epoch(expected.createdAt) && actual.vendorID == expected.vendorID
            }
        }
        guard !valid.isEmpty else { return nil }
        latest.report = report
        return Self(readings: latest, links: valid, checked: checked, activity: activity)
    }

    struct Advice {
        let selected: DashboardPlan.Entry
        let alternative: DashboardPlan.Entry?
        let label: String
        let pick: DashboardPlan.Entry?
        let replay: QuotaReplay.Margin?
        // A second option, not a reservation or an automatic change of rank.
        let parallel: DashboardPlan.Entry?
    }

    func advice(vendor: String, book: DashboardBook, minutes: Int, fable: Bool, now: Date,
                session: DashboardSession = .init(), reserved: Set<String> = []) -> Advice? {
        guard (0...WorkForecast.maxAge).contains(now.timeIntervalSince(checked)),
              let link = links[vendor], link.available.contains(link.selected),
              let anchor = readings.report.accounts.first(where: { $0.vendor == vendor && $0.dashboardID == link.selected })
        else { return nil }
        let label = vendor == "claude" && fable ? "Fable" : "wk"
        let plan = DashboardPlan(book: book, export: readings.report, anchor: anchor, label: label,
                                 now: now, minutes: minutes, history: readings.history, session: session)
        guard let current = plan.entries.first(where: { $0.row.dashboardID == link.selected }) else { return nil }
        let folder = book.profile(anchor).folder
        let assigned = folder.map { id in book.folders.contains(where: { $0.id == id }) } == true
        // Do not divert a job for a small change of rank. Prefer an already
        // selected, viable account. Only offer peers with measured pace.
        let options = [current] + plan.entries.filter {
            current.state != .incomplete && assigned && $0.id != current.id && link.available.contains($0.row.dashboardID)
        }
        var pick: DashboardPlan.Entry?
        var fallback: QuotaReplay.Margin?
        var parallel: DashboardPlan.Entry?
        let active = anchor.uniqueLogin == true && anchor.verifiedCallAt.map {
            (0..<180).contains(now.timeIntervalSince($0))
        } == true
        for entry in options where entry.state == .ready {
            if pick != nil {
                guard active, pick?.id == current.id, entry.row.uniqueLogin == true,
                      !reserved.contains(entry.id),
                      DialActivity.quietPeer(verified: entry.row.verifiedCallAt, call: entry.row.recentCallAt,
                                             increase: entry.row.lastIncreaseAt, at: now)
                else { continue }
            }
            let replay = QuotaReplay.assess(entry.row, label: label, minutes: minutes, now: now,
                                           generated: readings.report.generatedAt, history: readings.history[entry.row.dashboardID])
            if case .reset = replay { continue }
            if case .measured(let margin) = replay {
                if margin.remaining <= 0 { continue }
                if entry.id == current.id && entry.fit == .unknown { fallback = margin }
            }
            guard case .likely = entry.fit else { continue }
            if pick == nil {
                pick = entry
                if !active || entry.id != current.id { break }
            } else {
                parallel = entry
                break
            }
        }
        let alternative = pick.flatMap { $0.id == current.id ? nil : $0 }
        return Advice(selected: current, alternative: alternative, label: label,
                      pick: pick, replay: pick == nil ? fallback : nil, parallel: parallel)
    }
}
