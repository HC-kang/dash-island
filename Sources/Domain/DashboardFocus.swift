import Foundation

extension DashboardPlan {
    /// Run once when opening an unaddressed dashboard. Never sort the rail,
    /// retarget an open view on a timer, or treat a quota rise as a local call.
    static func initialAccount(in rows: [Row], generated: Date, now: Date, minutes: Int,
                               history: [String: QuotaHistory], session: DashboardSession,
                               matched: Set<String>) -> String? {
        var best: (id: String, danger: Date, call: Date)?
        for row in rows {
            guard matched.contains(row.dashboardID), row.uniqueLogin == true,
                  let call = row.verifiedCallAt, (0..<180).contains(now.timeIntervalSince(call)),
                  row.current(at: now, generated: generated) else { continue }
            let label = row.displayPeriod("")
            let state = row.dashboardState(label: label, current: true, now: now).0
            let danger: Date
            if state == .full {
                danger = .distantPast
            } else if case .interruption(_, let date) = TaskFit.assess(row, label: label, now: now,
                minutes: minutes, history: history[row.dashboardID], session: session, example: false) {
                danger = date
            } else {
                danger = .distantFuture
            }
            if let best, best.danger < danger || (best.danger == danger && best.call >= call) { continue }
            best = (row.id, danger, call)
        }
        return best?.id
    }

    /// The account page is about continuing one task. The allocation page
    /// ranks new work independently. Never displace a fit just to use a reset.
    func alternative(to selected: Entry, eligible: Set<String>, example: Bool) -> Entry? {
        if case .likely = selected.fit { return nil }
        guard let group = book.profile(selected.row).folder,
              book.folders.contains(where: { $0.id == group }) else { return nil }
        func verified(_ row: Row) -> Bool {
            row.uniqueLogin != false && (example || (eligible.contains(row.dashboardID) &&
                (!OrcaPreflight.services.contains(row.vendor) || row.uniqueLogin == true)))
        }
        guard verified(selected.row) else { return nil }
        return entries.first { other in
            let row = other.row
            guard other.id != selected.id, row.vendor == selected.row.vendor,
                  book.profile(row).folder == group, verified(row),
                  case .likely = other.fit else { return false }
            return DialActivity.quietPeer(verified: row.verifiedCallAt, call: row.recentCallAt,
                                          increase: row.lastIncreaseAt, at: now)
        }
    }
}

extension StatusExport.Account {
    /// By default the graph explains the forecast. Respect a manually chosen
    /// model or period, even when it has no reading on the next account.
    func trendPeriod(choice: String, current: Bool, now: Date, minutes: Int,
                     history: QuotaHistory?, session: DashboardSession, example: Bool) -> String {
        let label = displayPeriod(choice)
        guard choice.isEmpty, current else { return label }
        let (state, blocked) = dashboardState(label: label, current: true, now: now)
        if state == .full {
            return blocked.max { ($0.resetAt ?? .distantPast) < ($1.resetAt ?? .distantPast) }?.label ?? label
        }
        if case .interruption(let key, _) = TaskFit.assess(self, label: label, now: now, minutes: minutes,
            history: history, session: session, example: example) { return key }
        return label
    }
}

extension DashboardPlan.Entry {
    /// Comparison only. A historical peak must never become evidence of
    /// current pace, or promote an unknown fit to a backup recommendation.
    func comparison(minutes: Int, now: Date, generated: Date, history: QuotaHistory?,
                    session: DashboardSession) -> QuotaReplay? {
        guard state == .ready, fit == .unknown, let window,
              row.current(at: now, generated: generated),
              row.workWindows(window.label).allSatisfy({ session.allowsArchive(row, label: $0.label) })
        else { return nil }
        return QuotaReplay.assess(row, label: window.label, minutes: minutes, now: now,
                                  generated: generated, history: history)
    }
}

extension DashboardBook {
    /// Only spend space on a group label when a name can lead to two groups.
    func needsGroupLabel(_ row: Row, among visible: [Row]) -> Bool {
        let group = profile(row).folder
        let name = row.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.contains {
            $0.vendor == row.vendor && profile($0).folder != group &&
            $0.label.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }
}

extension DashboardPlan {
    /// Surface the earliest affected peer even when its row is below the fold.
    /// This is a warning, never an allocation or a recommendation.
    func nextInterruption(excluding id: String) -> (entry: Entry, date: Date)? {
        entries.compactMap { other -> (entry: Entry, date: Date)? in
            guard other.id != id, case .interruption(_, let date) = other.fit else { return nil }
            return (other, date)
        }.min { $0.date < $1.date }
    }
}
