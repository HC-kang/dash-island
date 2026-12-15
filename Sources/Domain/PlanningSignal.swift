import Foundation

/// Evaluate only matched, recent measurements. Notifications open a local
/// account, but never put an account label or folder name on the lock screen.
struct PlanningSignal {
    enum Kind: Equatable {
        case switchSoon, interruption, reserve, pass, recovered
        var message: String {
            switch self {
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

    static func evaluate(_ widgets: [WidgetViewModel], book: DashboardBook, now: Date,
                         recovered: Set<AccountID> = []) -> [Self] {
        var result = [Self]()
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
            guard fresh(w) else { continue }
            let group = peers(w)
            if group.count > 1, let folder = profile(w)?.folder {
                if recovered.contains(w.id), (w.glanceAccount.used ?? 1) < 1 {
                    result.append(Self(target: w.id, key: "back/\(w.id)", until: now.addingTimeInterval(600), kind: .recovered))
                }
                if group.first?.id == w.id, group.allSatisfy({ fresh($0) && ($0.glanceAccount.used ?? 0) >= 0.95 }) {
                    result.append(Self(target: w.id, key: "reserve/\(folder)/\(w.vendorID)", until: now.addingTimeInterval(21600), kind: .reserve))
                }
            }
            guard case .risk(let label, _, let reset) = w.forecast(minutes: 20, now: now) else { continue }
            let backup = WidgetViewModel.recommended(group.filter { $0.id != w.id && fresh($0) },
                                                     allowed: Set(group.map(\.id)), minutes: 20, now: now)
            // until already tracks expiry. Countdown rounding must not re-alert a live window.
            let key = "risk/\(w.id)/\(label)"
            result.append(Self(target: backup?.id ?? w.id, key: key, until: reset,
                               kind: backup == nil ? .interruption : .switchSoon))
        }
        return result
    }
}
