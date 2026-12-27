import Foundation

/// Runtime evidence belongs to a provider account, never to an Orca pane.
/// The host selection only affects advice for a new local launch.
struct ActiveQuotaRisk: Equatable, Identifiable {
    let id: AccountID
    let vendor: String
    let label: String
    let window: String
    let out: Date?
    let expires: Date

    let reset: Date
    struct Backup: Equatable {
        let id: AccountID
        let label: String
        let expires: Date
    }
    var backup: Backup? = nil
    var preparing = false
    var dashboardID: String { DashboardBook.key(vendor, id) }

    static func firstVisible(_ risks: [Self], group: UUID?, book: DashboardBook, now: Date) -> Self? {
        risks.first { risk in
            guard risk.expires > now else { return false }
            guard let group else { return true }
            return book.group(of: risk.dashboardID) == group
        }
    }

    static func resolve(_ widgets: [WidgetViewModel], book: DashboardBook, now: Date) -> [Self] {
        let risks = widgets.compactMap { detect($0, now: now) }
        guard !risks.isEmpty else { return [] }
        let alternatives = PlanningSignal.backups(widgets, book: book, now: now)
        return risks.sorted { ($0.out ?? .distantPast) < ($1.out ?? .distantPast) }.map {
            $0.withBackup(alternatives[$0.id], now: now)
        }
    }

    private func withBackup(_ peer: WidgetViewModel?, now: Date) -> Self {
        var risk = self
        if let peer,
           case .room(let safety) = peer.forecast(minutes: WorkForecast.warningMinutes, now: now),
           let stamp = peer.usageSnapshot?.fetchedAt, let success = peer.lastSuccessAt {
            let expiry = min(risk.expires, min(stamp, success).addingTimeInterval(WorkForecast.maxAge),
                             safety.addingTimeInterval(-WorkForecast.warningSpan))
            if expiry > now { risk.backup = Backup(id: peer.id, label: peer.title, expires: expiry) }
        }
        return risk
    }

    /// Where a click leads after a fresh check. The backup counts only while the
    /// check still names the one on screen.
    func target(after check: Self?, at now: Date) -> AccountID? {
        check?.backup?.id == backup?.id ? check?.destination(at: now) : nil
    }

    func destination(at now: Date) -> AccountID {
        if let backup, backup.expires > now { return backup.id }
        return id
    }

    static func detect(_ widget: WidgetViewModel, now: Date) -> Self? {
        guard widget.uniqueLogin != false, OrcaPreflight.services.contains(widget.vendorID), widget.readingIssue(at: now) == nil,
              let call = widget.verifiedCallAt, DialActivity.isRecent(call, at: now),
              let snapshot = widget.usageSnapshot, snapshot.ordinaryUsageAllowed != false,
              !snapshot.ownWindows.contains(where: { $0.cached == true || $0.accessBlocked == true }) else { return nil }
        let window: String, out: Date?, reset: Date
        var preparing = false
        switch widget.forecast(minutes: WorkForecast.warningMinutes, now: now) {
        case .risk(let name, let time, let boundary):
            window = name
            out = time
            reset = boundary
        case .full(let name, .some(let boundary)):
            window = name
            out = nil
            reset = boundary
        default:
            // Early warnings need sustained activity, not one usage jump.
            guard widget.uniqueLogin == true,
                  case .risk(let name, let time, let boundary) = widget.forecast(
                    minutes: 90, now: now, deadline: now.addingTimeInterval(45 * 60)),
                  time.timeIntervalSince(now) > WorkForecast.warningSpan,
                  snapshot.ownWindows.allSatisfy({ ($0.resetAt ?? .distantPast) > time }),
                  rising(widget, window: name, reset: boundary) else { return nil }
            preparing = true
            window = name
            out = time
            reset = boundary
        }
        let expiry = min(reset, call.addingTimeInterval(DialActivity.window), min(snapshot.fetchedAt, widget.lastSuccessAt ?? .distantPast).addingTimeInterval(WorkForecast.maxAge),
                         out ?? .distantFuture)
        guard expiry > now else { return nil }
        return Self(id: widget.id, vendor: widget.vendorID, label: widget.title,
                    window: window, out: out, expires: expiry, reset: reset, preparing: preparing)
    }

    private static func rising(_ widget: WidgetViewModel, window: String, reset: Date) -> Bool {
        let points = widget.workHistory.readings.suffix(3)
        guard points.count == 3, let last = points.last else { return false }
        var prior: Double?
        for point in points {
            guard point.plan == last.plan, point.ordinaryUsageAllowed != false,
                  let w = point.measuredOwnWindow(window), let boundary = w.resetAt,
                  DashboardTrend.sameReset(boundary, reset, vendor: widget.vendorID, label: window, observed: last.fetchedAt),
                  prior.map({ $0 < w.usedFraction }) ?? true else { return false }
            prior = w.usedFraction
        }
        return true
    }

    func message(now: Date) -> String {
        let name = WorkForecast.windowName(window)
        if let out { return String(localized: "\(name) may run out at \(UsagePace.clock(out, now: now))") }
        return String(localized: "\(name) limit reached")
    }
}

/// Bounded, display-only data for the optional Orca status item. No prompts,
/// identifiers, usage events or credentials cross this boundary.
struct OrcaBrief: Codable, Equatable {
    var nonce: String?
    let version: Int
    let text: String
    let tooltip: String
    let tone: String
    let until: Double

    static func clipped(_ value: String, _ length: Int) -> String {
        let cleaned = value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }
        var result = ""
        for c in String(cleaned) {
            if result.utf16.count + c.utf16.count > length - 1 { return result + "…" }
            result.append(c)
        }
        return result
    }

    init(text: String, tooltip: String, tone: String, expiry: Date) {
        version = 1
        self.text = Self.clipped(text, 64)
        self.tooltip = Self.clipped(tooltip, 256)
        self.tone = tone
        until = (expiry.timeIntervalSince1970 * 1000).rounded(.down)
    }

    private static func name(_ raw: String) -> String {
        // Account labels are sometimes e-mail addresses.
        guard raw.contains("@") else { return clipped(raw, 22) }
        return String(raw.prefix(1)) + "***"
    }

    static func risk(_ risk: ActiveQuotaRisk, now: Date) -> Self {
        let provider = UsageOverview.name(risk.vendor)
        let detail = risk.message(now: now)
        let backup = risk.backup.flatMap { $0.expires > now ? $0 : nil }
        let next = backup.map { String(localized: "20 min backup: \(name($0.label))") }
            ?? String(localized: "Next reset \(UsagePace.clock(risk.reset, now: now))")
        let text = "\(provider) / \(name(risk.label)) / \(detail)"
        return Self(text: text, tooltip: text + " / " + next,
                    tone: "warning", expiry: backup?.expires ?? risk.expires)
    }

    static func start(_ advice: OrcaPreflight.Advice, checked: Date, now: Date, minutes: Int) -> Self {
        let selected = advice.selected
        let row = advice.pick?.row ?? selected.row
        let service = UsageOverview.name(row.vendor)
        let end = min(checked, row.lastSuccessAt ?? checked).addingTimeInterval(WorkForecast.maxAge)
        let expiry = min(end, row.workWindows(advice.label).compactMap(\.resetAt).min() ?? end)
        let prefix = String(localized: "New local tasks / \(minutes) min")
        let account = Self.name(row.label)
        let name = "\(service) / \(account)"
        let duration = Double(minutes * 60)
        if let pick = advice.pick, case .likely(_, let until) = pick.fit {
            let suggestion = String(localized: "Start with \(account)")
            var end = min(expiry, until.addingTimeInterval(-duration))
            var note = String(localized: "Based on recent pace")
            if let other = advice.parallel, case .likely(_, let safe) = other.fit,
               let stamp = other.row.lastSuccessAt, let call = row.verifiedCallAt {
                end = min(end, stamp.addingTimeInterval(WorkForecast.maxAge),
                          safe.addingTimeInterval(-duration), call.addingTimeInterval(DialActivity.window))
                note = String(localized: "For parallel work: \(Self.name(other.row.label))")
            }
            return Self(text: "\(service) / \(suggestion)", tooltip: prefix + " / " + suggestion + " / " + note,
                        tone: "accent", expiry: end)
        }
        if let margin = advice.replay, let boundary = row.workWindows(advice.label).compactMap(\.resetAt).min() {
            let note = String(localized: "Replay / \(margin.remaining)% left")
            return Self(text: "\(name) / \(note)", tooltip: prefix + " / " + note + " / " +
                        String(localized: "Assumes unchanged limits"), tone: "neutral", expiry: min(expiry, boundary.addingTimeInterval(-duration)))
        }
        let risk = selected.state == .full || selected.fit.atRisk
        var deadline = min(expiry, now.addingTimeInterval(60))
        let detail: String
        if case .interruption(let key, let date) = selected.fit {
            deadline = min(deadline, date)
            detail = String(localized: "\(WorkForecast.windowName(key)) may run out at \(UsagePace.clock(date, now: now))")
        } else if selected.state == .full {
            detail = String(localized: "At limit")
        } else { detail = String(localized: "Check limits") }
        return Self(text: "\(name) / \(detail)", tooltip: prefix + " / " + detail,
                    tone: risk ? "warning" : "neutral", expiry: deadline)
    }
}
