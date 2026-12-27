import Foundation

/// What the compact island shows at rest: a severity for the rim and two short
/// ear strings. Pure so thresholds and copy are unit-tested.
struct IslandGlance: Equatable, Sendable {
    enum Level: Int, Comparable, Sendable {
        case normal, warning, critical
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    struct Account: Equatable, Sendable {
        var title: String
        /// Highest reported window used fraction; nil while nothing is reported.
        var used: Double?
        /// Reset of that window.
        var resetAt: Date?
        var health: AccountHealth
        var awaiting: Bool = false
        /// Short window name ("5h", "wk", "Fable") of `used`.
        var window: String? = nil
        var vendor: String = ""
        var needsSignIn = false
        var unavailable = false
    }

    static let warnAt = 0.80
    static let criticalAt = 0.95

    /// When the compact ears draw. Auto: only without a physical notch, where the
    /// menu-bar center is empty; on a notched display they would cover menu items.
    enum EarsMode: String, CaseIterable, Sendable {
        case auto, always, never
        func shows(hasNotch: Bool) -> Bool {
            switch self {
            case .auto: return !hasNotch
            case .always: return true
            case .never: return false
            }
        }
    }

    var level: Level
    /// Worst account, e.g. "work 72%".
    var leading: String?
    /// "needs sign-in" / "N need sign-in" when accounts need sign-in, else the worst window's reset countdown.
    var trailing: String?
    var accessibility: String

    /// Keep the limiting percentage and its reset together. Never sum
    /// percentages across different subscription allowances.
    static func make(accounts: [Account], now: Date, totalVendors: Set<String> = []) -> IslandGlance {
        let worst = accounts.filter { $0.used != nil }.max { ($0.used ?? 0) < ($1.used ?? 0) }
        let broken = accounts.filter(\.needsSignIn).count

        var level = Level.normal
        for a in accounts {
            if a.health == .error { level = max(level, .critical) }
            if (a.health == .warn || a.unavailable) && !a.awaiting { level = max(level, .warning) }
            if let u = a.used, u >= criticalAt { level = max(level, .critical) }
            else if let u = a.used, u >= warnAt { level = max(level, .warning) }
        }

        let counted = accounts.filter { totalVendors.contains($0.vendor) }
        let total = !counted.isEmpty
        let known = counted.filter { $0.used != nil && !$0.unavailable }
        let available = known.filter { ($0.used ?? 1) < 1 }.count
        let unknown = counted.count - known.count
        let fallback = accounts.first { $0.needsSignIn || $0.health == .error || ($0.unavailable && !$0.awaiting) }
        let leading = total ? String(localized: "\(available)/\(counted.count) available") : (worst.map(label) ?? fallback?.title)
        let reset = total ? nil : worst?.resetAt
        let trailing: String?
        if broken > 0, total, unknown > broken, counted.filter(\.needsSignIn).count == broken {
            trailing = String(localized: "\(unknown) unknown, \(broken) sign-in")
        } else if broken > 0 {
            trailing = broken == 1 ? String(localized: "needs sign-in") : String(localized: "\(broken) need sign-in")
        } else if accounts.contains(where: { $0.health == .error }) {
            trailing = String(localized: "Reading failed")
        } else if unknown > 0 {
            trailing = String(localized: "\(unknown) unknown")
        } else if !total && accounts.contains(where: { $0.unavailable && !$0.awaiting }) {
            trailing = String(localized: "Check status")
        } else if let reset {
            trailing = "↻ " + countdown(reset.timeIntervalSince(now))
        } else {
            trailing = nil
        }
        let spoken = [leading, trailing].compactMap { $0 }.joined(separator: ", ")
        return IslandGlance(level: level, leading: leading, trailing: trailing,
                            accessibility: spoken.isEmpty ? String(localized: "No usage reported") : spoken)
    }

    static func make(widgets: [WidgetViewModel], totalVendors: [String]) -> IslandGlance {
        make(accounts: widgets.map(\.glanceAccount), now: Date(), totalVendors: Set(totalVendors))
    }

    private static func label(_ a: Account) -> String {
        [a.title, a.window, "\(percent(a.used ?? 0))%"].compactMap { $0 }.joined(separator: " ")
    }

    static func percent(_ f: Double) -> Int {
        // Preserve real empty and full endpoints after rounding.
        guard f.isFinite, f > 0 else { return 0 }
        guard f < 1 else { return 100 }
        return min(99, max(1, Int((f * 100).rounded())))
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return String(localized: "now") }
        let m = Int(seconds / 60)
        if m < 60 { return String(localized: "\(m)m") }
        if m < 24 * 60 { return m % 60 == 0 ? String(localized: "\(m / 60)h") : String(localized: "\(m / 60)h \(m % 60)m") }
        let h = m / 60
        return h % 24 == 0 ? String(localized: "\(h / 24)d") : String(localized: "\(h / 24)d \(h % 24)h")
    }

    /// Countdown for a tooltip: the last minute reads "<1m", never "0m".
    static func resetText(_ reset: Date, now: Date = Date()) -> String {
        let seconds = reset.timeIntervalSince(now)
        return seconds > 0 && seconds < 60 ? String(localized: "<1m") : countdown(seconds)
    }
}

extension WidgetViewModel {
    var glanceAccount: IslandGlance.Account {
        let own = usageSnapshot?.ownWindows.filter(\.isReported) ?? []
        let full = own.filter { $0.usedFraction >= 1 }
        let top = own.max { $0.usedFraction < $1.usedFraction }
        let reset = full.isEmpty ? top?.resetAt : (full.contains { $0.resetAt == nil } ? nil : full.compactMap(\.resetAt).max())
        let required = usageSnapshot?.requiredCommonWindows(vendor: vendorID) ?? []
        let missing = !Set(own.map(\.kind)).isSuperset(of: required)
        #if ISLAND_PREVIEW
        let denied = vendorID == "codex" && usageSnapshot?.ordinaryUsageAllowed != true
        #else
        let denied = usageSnapshot?.ordinaryUsageAllowed == false
        #endif
        let invalid = staleAtBuild || missing || own.isEmpty || own.contains { $0.accessBlocked == true } || usageSnapshot?.monthlyLookupFailed == true || denied || vendorID == "agy" || own.contains { $0.resetAt == nil || $0.cached == true }
        return .init(title: title, used: staleAtBuild ? nil : top?.usedFraction,
                     resetAt: invalid ? nil : reset, health: health, awaiting: isAwaitingFirstSample,
                     window: full.count > 1 ? full.map(\.displayLabel).joined(separator: "/") : top?.displayLabel,
                     vendor: vendorID, needsSignIn: needsReauth, unavailable: invalid)
    }
}
