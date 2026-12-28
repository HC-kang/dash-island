import Foundation

/// Session-local history. No token counters, cross-account joins or extra polls.
struct WorkHistory: Equatable, Sendable {
    private(set) var readings: [UsageSnapshot] = []

    mutating func record(_ snapshot: UsageSnapshot) {
        guard snapshot.error == nil, snapshot.primary.isReported else {
            readings.removeAll()
            return
        }
        let date = snapshot.fetchedAt
        if let last = readings.last, date <= last.fetchedAt { readings.removeAll() }
        // Monthly polling is throttled to 15 min. Allow two extra minutes
        // per interval for the scheduler tick and fetch jitter.
        readings.removeAll {
            let age = date.timeIntervalSince($0.fetchedAt)
            return age > (Self.monthly($0) ? 2040 : 1800)
        }
        readings.append(snapshot)
    }

    private static func monthly(_ snapshot: UsageSnapshot) -> Bool {
        snapshot.ownWindows.contains { $0.kind == .monthly && $0.cached != true }
    }

    /// Busy polls can be just two minutes apart. Retain a ten-minute baseline
    /// and a recent interval instead of always picking the last three polls.
    func exhaustion(for window: WindowUsage, now: Date, vendor: String? = nil) -> Date? {
        guard window.cached != true, let current = readings.last, let reset = window.resetAt else { return nil }
        let maximumGap: TimeInterval = window.kind == .monthly ? 1020 : 900
        var recent: (Date, Double)?
        var previous = window.usedFraction
        for sample in readings.dropLast().reversed() {
            if current.fetchedAt.timeIntervalSince(sample.fetchedAt) > maximumGap * 2 { break }
            let matching = sample.allWindows.filter { $0.kind == window.kind && $0.displayLabel == window.displayLabel }
            guard matching.count == 1, let value = matching.first, value.isReported,
                  let old = value.resetAt,
                  DashboardTrend.sameReset(old, reset, vendor: vendor, label: window.displayLabel, observed: current.fetchedAt),
                  (0...previous).contains(value.usedFraction) else { break }
            previous = value.usedFraction
            if value.cached == true { continue }
            let span = current.fetchedAt.timeIntervalSince(sample.fetchedAt)
            if recent == nil {
                if span < 120 { continue }
                guard span <= maximumGap else { break }
                recent = (sample.fetchedAt, previous)
                continue
            }
            guard let recent else { break }
            let firstGap = recent.0.timeIntervalSince(sample.fetchedAt)
            if firstGap > maximumGap { break }
            let delta = window.usedFraction - previous
            guard firstGap >= 120, span >= 600, delta >= 0.01 - 1e-10 else { continue }
            let rate = max(delta / span, (window.usedFraction - recent.1) / current.fetchedAt.timeIntervalSince(recent.0))
            guard rate.isFinite, rate > 0 else { return nil }
            return current.fetchedAt.addingTimeInterval((1 - window.usedFraction) / rate)
        }
        return nil
    }
}

extension UsageSnapshot {
    /// Vendors whose plans have a five-hour and a weekly limit together.
    static let pairedVendors: Set<VendorID> = ["claude", "codex"]

    func requiredCommonWindows(vendor: VendorID) -> [UsageWindowKind] {
        if vendor == "codex", codexWeeklyOnly == true, ordinaryUsageAllowed == true { return [.weekly] }
        if vendor == "claude", claudeWeeklyOnly == true { return [.weekly] }
        return Self.pairedVendors.contains(vendor) ? [.fiveHour, .weekly] : []
    }

    var ownWindows: [WindowUsage] { [primary, secondary].compactMap { $0 } }
    var modelWindows: [WindowUsage] { [tertiary].compactMap { $0 } + extras }
    var allWindows: [WindowUsage] { ownWindows + modelWindows }
    func scopes(for vendor: VendorID) -> [WindowUsage] {
        vendor == "agy" ? allWindows : modelWindows
    }

    /// The one common window with this label, when this poll measured it and it allows use.
    func measuredOwnWindow(_ label: String) -> WindowUsage? {
        let matches = ownWindows.filter { $0.displayLabel == label }
        guard matches.count == 1, let window = matches.first, window.isReported,
              window.cached != true, window.accessBlocked != true else { return nil }
        return window
    }
}

/// Duration is a horizon, not an inferred number of tokens.
enum WorkForecast: Equatable, Sendable {
    enum Reason: String, Sendable {
        case waiting, stale, failure, missing, samples, reset, access, identity, chooseModel
        var label: String {
            switch self {
            case .chooseModel: return String(localized: "Choose a model to check its quota")
            case .waiting: return String(localized: "Waiting for a reading")
            case .stale: return String(localized: "Previous reading")
            case .failure: return String(localized: "Reading failed")
            case .missing: return String(localized: "Incomplete limits")
            case .samples: return String(localized: "Not enough usage history")
            case .reset: return String(localized: "Check again after reset")
            case .access: return String(localized: "Access not confirmed")
            case .identity: return String(localized: "Account identity could not be verified.")
            }
        }
    }
    case hold(Reason)
    case full(String, Date?)
    case risk(String, Date, Date)
    case room(Date)

    static let durations = [20, 90, 180]
    /// Limits that may run out this soon raise a warning. One of `durations`.
    static let warningMinutes = 20
    static let warningSpan = TimeInterval(warningMinutes * 60)
    static let maxAge: TimeInterval = 300

    /// Whether a reading is new enough. A time in the future is not.
    static func isFresh(_ date: Date, at now: Date, within age: TimeInterval = maxAge) -> Bool {
        (0...age).contains(now.timeIntervalSince(date))
    }

    // Allow a complete idle polling interval plus scheduling jitter for
    // display only. Forecasts and recommendations still require a fresh poll.
    static let displayAge: TimeInterval = 17 * 60

    static func windowName(_ name: String) -> String {
        name.components(separatedBy: ", ").map { value in
            switch value {
            case "5h": return String(localized: "5-hour")
            case "wk": return String(localized: "Weekly")
            case "mo": return String(localized: "Monthly")
            default: return value
            }
        }.joined(separator: ", ")
    }

    static func gapMinutes(from out: Date, to reset: Date, end: Date) -> Int {
        let gap = min(reset, end).timeIntervalSince(out)
        guard gap > 0 else { return 0 }
        return max(1, Int((gap / 60).rounded()))
    }

    var label: String {
        switch self {
        case .hold(let reason): return reason.label
        case .full(let name, _): return String(localized: "\(Self.windowName(name)) limit reached")
        case .risk(let name, _, _): return String(localized: "\(Self.windowName(name)) may run out")
        case .room: return String(localized: "Likely enough time")
        }
    }

    var code: String {
        switch self {
        case .hold(let reason): return reason.rawValue
        case .full: return "full"
        case .risk: return "risk"
        case .room: return "room"
        }
    }

    static func assess(snapshot: UsageSnapshot, history: WorkHistory, required: [UsageWindowKind],
                       model: String? = nil, minutes: Int, now: Date, deadline: Date? = nil,
                       vendor: VendorID = "codex") -> WorkForecast {
        guard durations.contains(minutes), (!required.isEmpty || vendor == "agy"), snapshot.error == nil,
              isFresh(snapshot.fetchedAt, at: now) else { return .hold(.stale) }
        let modelOnly = vendor == "agy"
        if modelOnly && model == nil { return .hold(.chooseModel) }
        let own = modelOnly ? [] : snapshot.ownWindows
        guard Set(own.map(\.kind)).count == own.count, !own.contains(where: { $0.kind == .unknown })
        else { return .hold(.missing) }
        var windows = own
        var missing = snapshot.monthlyLookupFailed == true || !modelOnly && !required.allSatisfy { kind in own.contains { $0.kind == kind } }
        if let model {
            let scope = snapshot.scopes(for: vendor).filter { $0.scopeName == model }
            guard Set(scope.map(\.kind)).count == scope.count, (modelOnly || !scope.contains(where: { $0.kind == .unknown })) else { return .hold(.missing) }
            let expected = Set(history.readings.flatMap { $0.scopes(for: vendor) }
                .filter { $0.scopeName == model }.map(\.kind))
            missing = missing || scope.isEmpty || !Set(scope.map(\.kind)).isSuperset(of: expected)
            windows += scope
        }
        let valid = windows.filter { $0.isReported && (0...1).contains($0.usedFraction)
            && ($0.resetAt.map { $0 > now && $0.timeIntervalSince1970.isFinite } ?? true) }
        missing = missing || valid.count != windows.count || valid.contains { $0.resetAt == nil }
        let full = valid.filter { $0.usedFraction == 1 }
        if !full.isEmpty {
            return .full(full.map(\.displayLabel).joined(separator: ", "), missing ? nil : full.compactMap(\.resetAt).max())
        }
        guard !missing else { return .hold(.missing) }
        if snapshot.ordinaryUsageAllowed == false || windows.contains(where: { $0.accessBlocked == true }) { return .hold(.access) }
        #if ISLAND_PREVIEW
        guard vendor != "codex" || snapshot.ordinaryUsageAllowed == true else { return .hold(.access) }
        #endif
        guard history.readings.last == snapshot else { return .hold(.samples) }
        let end = deadline ?? now.addingTimeInterval(Double(minutes) * 60)
        guard end > now else { return .hold(.stale) }
        var earliest: (String, Date, Date)?
        var safety = Date.distantFuture
        var insufficient = false
        for window in valid {
            guard let reset = window.resetAt, let out = history.exhaustion(for: window, now: now, vendor: vendor), out > now else {
                insufficient = true
                continue
            }
            safety = min(safety, min(out, reset))
            if out.timeIntervalSince(end) <= 0.001, reset.timeIntervalSince(out) > 0.001,
               out < (earliest?.1 ?? .distantFuture) {
                earliest = (window.displayLabel, out, reset)
            }
        }
        if let (name, out, reset) = earliest { return .risk(name, out, reset) }
        if insufficient { return .hold(.samples) }
        if safety <= end { return .hold(.reset) }
        return .room(safety)
    }
}

extension WidgetViewModel {
    func readingIssue(at now: Date, maxAge: TimeInterval = WorkForecast.maxAge) -> WorkForecast.Reason? {
        if identityMismatch { return .identity }
        if latestFailed || needsReauth || errorCaption != nil || health == .error { return .failure }
        guard !isAwaitingFirstSample, let s = usageSnapshot, let success = lastSuccessAt else { return .waiting }
        guard s.error == nil, !restoredReading,
              WorkForecast.isFresh(success, at: now, within: maxAge),
              WorkForecast.isFresh(s.fetchedAt, at: now, within: maxAge),
              vendorID == "agy" || !s.ownWindows.contains(where: { $0.resetAt.map { $0 <= now } ?? false })
        else { return .stale }
        return nil
    }

    func forecast(minutes: Int, now: Date, model: String? = nil, deadline: Date? = nil) -> WorkForecast {
        if let issue = readingIssue(at: now) { return .hold(issue) }
        guard let s = usageSnapshot else { return .hold(.waiting) }
        let required: [UsageWindowKind]
        switch vendorID {
        case "codex", "claude": required = s.requiredCommonWindows(vendor: vendorID)
        case "grok":
            // Some plans only report one period. Do not silently forget a period
            // previously observed for this account when one endpoint fails.
            let kinds = Set(([s] + workHistory.readings).flatMap(\.ownWindows).map(\.kind))
            guard kinds.isSubset(of: [.weekly, .monthly]) else { return .hold(.missing) }
            required = Array(kinds)
        case "agy": required = []
        default: return .hold(.missing)
        }
        return WorkForecast.assess(snapshot: s, history: workHistory, required: required,
                                   model: model, minutes: minutes, now: now, deadline: deadline, vendor: vendorID)
    }

    static func recommended(_ widgets: [Self], allowed: Set<AccountID>, minutes: Int, now: Date) -> Self? {
        var best: (Self, Date)?
        for w in widgets where allowed.contains(w.id) {
            if case .room(let until) = w.forecast(minutes: minutes, now: now),
               until > (best?.1 ?? .distantPast) { best = (w, until) }
        }
        return best?.0
    }
}
