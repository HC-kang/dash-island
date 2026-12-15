import Foundation

/// Evaluate only matched, recent measurements. Notifications open a local
/// account, but never put an account label or folder name on the lock screen.
struct PlanningSignal {
    enum Kind: Equatable {
        case prepare, switchSoon, interruption, reserve, pass, recovered
        var message: String {
            switch self {
            case .prepare: return String(localized: "Save a checkpoint before the next long task.")
            case .switchSoon: return String(localized: "A limit may run out within 20 minutes. Open the suggested backup account.")
            case .interruption: return String(localized: "A limit may run out within 20 minutes. No confirmed backup.")
            case .reserve: return String(localized: "Every account in this group has 5% or less left on a shared limit.")
            case .pass: return String(localized: "A reset pass expires within 24 hours. Check its scope before use.")
            case .recovered: return String(localized: "A backup account in this group is available again.")
            }
        }
    }

    let target: AccountID
    let key: String
    let until: Date
    let kind: Kind

    var source: AccountID? = nil
    var out: Date? = nil
    var issued: Date? = nil
    var groupID: UUID? = nil
    var window: String? = nil

    func message(at now: Date) -> String {
        guard let out else { return kind.message }
        let clock = UsagePace.clock(out, now: now)
        if kind == .prepare {
            return String(localized: "At this pace the limit may run out at \(clock). Save a checkpoint before the next long task.")
        }
        if kind == .switchSoon {
            return String(localized: "May run out at \(clock). Check the backup in your dashboard.")
        }
        let reset = UsagePace.clock(until, now: now)
        return String(localized: "May run out at \(clock). No confirmed backup. Resets \(reset).")
    }

    // Authorization and earlier notifications in a batch can suspend delivery.
    // Do not reuse a forecast after a new login or a changed backup choice.
    func stillCurrent(in widgets: [WidgetViewModel], book: DashboardBook, now: Date,
                      login: (AccountID) -> Date?) -> Bool {
        guard let source, let issued, (0..<60).contains(now.timeIntervalSince(issued)),
              let out, out > now, [source, target].allSatisfy({ (login($0) ?? .distantFuture) <= issued })
        else { return false }
        return Self.evaluate(widgets, book: book, now: now).contains {
            $0.key == key && $0.target == target && $0.groupID == groupID && $0.kind == kind &&
            $0.window == window && $0.until == until && $0.out == out
        }
    }

    func suppressed(by sent: [String: Date], now: Date) -> Bool {
        var keys = [key]
        if kind == .prepare { keys.append("risk/" + key.dropFirst("prepare/".count)) }
        return keys.contains { k in
            guard let expiry = sent[k], expiry > now else { return false }
            return source == nil || abs(expiry.timeIntervalSince(until)) <= 2
        }
    }

    // Only common limits are observable here. Never promise a model-specific slot.
    static func backups(_ widgets: [WidgetViewModel], book: DashboardBook, now: Date) -> [AccountID: WidgetViewModel] {
        // The notch and notification click must allocate the same backup.
        // A quiet forecast cannot take the only backup from running work.
        let order = widgets.compactMap { w -> (WidgetViewModel, Int, Date)? in
            switch w.forecast(minutes: 20, now: now) {
            case .full where ActiveQuotaRisk.detect(w, now: now) != nil: return (w, 0, .distantPast)
            case .risk(_, let date, _):
                let active = ActiveQuotaRisk.detect(w, now: now) != nil
                return (w, active ? 1 : 2, date)
            default: return nil
            }
        }.sorted { ($0.1, $0.2) < ($1.1, $1.2) }
        var result = [AccountID: WidgetViewModel]()
        var used = Set<AccountID>()
        for (w, _, _) in order {
            guard let peer = backup(for: w, among: widgets, book: book, now: now, excluding: used) else { continue }
            result[w.id] = peer
            used.insert(peer.id)
        }
        return result
    }

    private static func backup(for w: WidgetViewModel, among widgets: [WidgetViewModel],
                       book: DashboardBook, now: Date, excluding: Set<AccountID>) -> WidgetViewModel? {
        func folder(_ item: WidgetViewModel) -> UUID? {
            book.profiles[item.vendorID + "/" + item.id.short]?.folder
        }
        let joined = OrcaPreflight.services.contains(w.vendorID)
        guard w.uniqueLogin != false, !joined || w.uniqueLogin == true,
              let group = folder(w), book.folders.contains(where: { $0.id == group }),
              widgets.filter({ $0.id.short == w.id.short }).count == 1 else { return nil }
        let options = widgets.filter {
            !excluding.contains($0.id) && $0.id != w.id && $0.vendorID == w.vendorID && folder($0) == group &&
            $0.uniqueLogin != false && (!joined || $0.uniqueLogin == true) &&
            DialActivity.quietPeer(verified: $0.verifiedCallAt, call: $0.recentCallAt, increase: $0.lastIncreaseAt, at: now) &&
            $0.usageSnapshot?.ownWindows.contains(where: { $0.cached == true }) == false &&
            !$0.glanceAccount.unavailable && $0.readingIssue(at: now) == nil
        }.filter { peer in widgets.filter { $0.id.short == peer.id.short }.count == 1 }
        return WidgetViewModel.recommended(options, allowed: Set(options.map(\.id)), minutes: 20, now: now)
    }

    // Resolve again at click time, using the current login and group. A notification
    // cannot reserve a login or transfer an old suggestion to another account.
    func destination(in widgets: [WidgetViewModel], book: DashboardBook, now: Date) -> AccountID? {
        guard let source, let current = widgets.first(where: { $0.id == source }) else { return nil }
        guard let out, now < out, now < until, let groupID,
              book.profiles[current.vendorID + "/" + source.short]?.folder == groupID,
              case .risk(let label, _, let reset) = current.forecast(minutes: 20, now: now),
              key == "risk/\(source)/\(label)", abs(reset.timeIntervalSince(until)) <= 2,
              Self.backups(widgets, book: book, now: now)[source]?.id == target
        else { return source }
        return target
    }

    static func evaluate(_ widgets: [WidgetViewModel], book: DashboardBook, now: Date,
                         recovered: Set<AccountID> = []) -> [Self] {
        var result = [Self]()
        lazy var alternatives = backups(widgets, book: book, now: now)
        func profile(_ w: WidgetViewModel) -> DashboardBook.Profile? {
            book.profiles[w.vendorID + "/" + w.id.short]
        }
        func peers(_ w: WidgetViewModel) -> [WidgetViewModel] {
            guard let folder = profile(w)?.folder, book.folders.contains(where: { $0.id == folder }) else { return [] }
            return widgets.filter { $0.vendorID == w.vendorID && profile($0)?.folder == folder }
        }
        func fresh(_ w: WidgetViewModel) -> Bool {
            w.readingIssue(at: now) == nil && !w.glanceAccount.unavailable &&
                w.usageSnapshot?.ordinaryUsageAllowed != false
        }
        for w in widgets where w.readingIssue(at: now) == nil {
            let manual = profile(w)?.passes ?? []
            let passes = manual.isEmpty ? w.usageSnapshot?.resetPasses ?? [] : manual
            for pass in passes where !pass.unavailable && pass.count > 0 {
                guard let expiry = pass.expiry, expiry > now, expiry.timeIntervalSince(now) <= 86400 else { continue }
                result.append(Self(target: w.id, key: "pass/\(w.id)/\(Int(expiry.timeIntervalSince1970))", until: expiry, kind: .pass))
            }
            guard fresh(w), w.uniqueLogin != false else { continue }
            let group = peers(w)
            if group.count > 1, let folder = profile(w)?.folder {
                if recovered.contains(w.id), (w.glanceAccount.used ?? 1) < 1 {
                    result.append(Self(target: w.id, key: "back/\(w.id)", until: now.addingTimeInterval(600), kind: .recovered))
                }
                if group.first?.id == w.id, group.allSatisfy({ fresh($0) && ($0.glanceAccount.used ?? 0) >= 0.95 }) {
                    result.append(Self(target: w.id, key: "reserve/\(folder)/\(w.vendorID)", until: now.addingTimeInterval(21600), kind: .reserve))
                }
            }
            guard case .risk(let label, let out, let reset) = w.forecast(minutes: 20, now: now) else {
                if let risk = ActiveQuotaRisk.detect(w, now: now), risk.preparing {
                    result.append(Self(target: w.id, key: "prepare/\(w.id)/\(risk.window)", until: risk.reset,
                                       kind: .prepare, source: w.id, out: risk.out, issued: now, window: risk.window))
                }
                continue
            }
            let backup = alternatives[w.id]
            // until already tracks expiry. Countdown rounding must not re-alert a live window.
            let key = "risk/\(w.id)/\(label)"
            result.append(Self(target: backup?.id ?? w.id, key: key, until: reset,
                               kind: backup == nil ? .interruption : .switchSoon, source: w.id, out: out,
                               issued: now, groupID: profile(w)?.folder, window: label))
        }
        return result
    }
}
