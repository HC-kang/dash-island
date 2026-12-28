import Foundation

/// The needle is a smoothed rate. A colored card requires separate,
/// timestamped evidence. An API increase does not establish a call time.
enum DialActivity: Equatable {
    case quiet, call, increase

    /// How long one observation marks an account as in use.
    static let window: TimeInterval = 180

    /// A time in the future is neither recent nor quiet.
    static func isRecent(_ date: Date, at now: Date) -> Bool {
        (0..<window).contains(now.timeIntervalSince(date))
    }

    static func signal(call: Date?, increase: Date?, at now: Date) -> Self {
        if let call, isRecent(call, at: now) { return .call }
        if let increase, isRecent(increase, at: now) { return .increase }
        return .quiet
    }

    static func quietPeer(verified: Date?, call: Date?, increase: Date?, at now: Date) -> Bool {
        [verified, call, increase].compactMap { $0 }.allSatisfy { now.timeIntervalSince($0) >= window }
    }

    var label: String? {
        switch self {
        case .quiet: return nil
        case .call: return String(localized: "Recent local activity")
        case .increase: return String(localized: "Recent usage increase")
        }
    }
}

/// Timestamped evidence that an account is in use.
protocol ActivityEvidence {
    var verifiedCallAt: Date? { get }
    var recentCallAt: Date? { get }
    var lastIncreaseAt: Date? { get }
}

extension ActivityEvidence {
    /// No sign of running work, so the account can take other work.
    func isQuiet(at now: Date) -> Bool {
        DialActivity.quietPeer(verified: verifiedCallAt, call: recentCallAt, increase: lastIncreaseAt, at: now)
    }
}

extension StatusExport.Account: ActivityEvidence {}
extension WidgetViewModel: ActivityEvidence {}

struct ResetPass: Codable, Equatable, Identifiable, Sendable {
    enum Scope: String, Codable, CaseIterable, Sendable {
        case fable, all, common, unknown
        var title: String {
            switch self {
            case .fable: return String(localized: "Fable only")
            case .all: return String(localized: "All limits")
            case .common: return String(localized: "5h + weekly")
            case .unknown: return String(localized: "Scope unknown")
            }
        }
    }
    var id = UUID()
    var scope: Scope
    var count: Int
    var expiry: Date?
    var unavailable = false

    /// Codex reports a number of credits, never their scope or expiry.
    static func credits(_ count: Int) -> [ResetPass] {
        count > 0 ? [ResetPass(scope: .unknown, count: count)] : []
    }

    func expiresWithinDay(of now: Date) -> Bool {
        guard let expiry else { return false }
        return expiry > now && expiry.timeIntervalSince(now) <= 86400
    }
}

extension StatusExport.Account {
    /// The first row with this label.
    func window(_ label: String) -> StatusExport.Window? { windows.first { $0.label == label } }

    /// Nil when the label is missing or repeated. Two rows for one limit prove nothing.
    func uniqueWindow(_ label: String) -> StatusExport.Window? {
        let matches = windows.filter { $0.label == label }
        return matches.count == 1 ? matches.first : nil
    }

    func workWindows(_ label: String) -> [StatusExport.Window] {
        windows.filter { $0.label == label || (vendor != "agy" && ["5h", "wk", "mo"].contains($0.label)) }
    }

    func dashboardState(label: String, current: Bool, now: Date) -> (DashboardPlan.State, [StatusExport.Window]) {
        guard uniqueLogin != false, accessDenied != true else { return (.incomplete, []) }
        let relevant = workWindows(label)
        let reliable = current && relevant.contains(where: { $0.label == label }) && missingPair == nil &&
            Set(relevant.map(\.label)).count == relevant.count &&
            relevant.allSatisfy { $0.usable(at: now) }
        let full = relevant.filter { $0.usedPercent == 100 }
        let confirmed = full.filter { current && $0.usable(at: now) && uniqueWindow($0.label) != nil }
        let state: DashboardPlan.State = !confirmed.isEmpty ? .full : reliable ? .ready : .incomplete
        return (state, confirmed)
    }

    var usesWeeklyQuotaOnly: Bool {
        ((vendor == "claude" && claudeWeeklyOnly == true) ||
         (vendor == "codex" && codexWeeklyOnly == true)) &&
            windows.contains { $0.label == "wk" } && !windows.contains { $0.label == "5h" }
    }

    var missingPair: String? {
        guard UsageSnapshot.pairedVendors.contains(vendor), !usesWeeklyQuotaOnly else { return nil }
        return ["5h","wk"].first { key in !windows.contains { $0.label == key } }
    }

    /// The common short window may be absent on an otherwise current weekly
    /// report. This supports a conditional weekly estimate, never a work recommendation.
    func weeklyOnlyForecast(label: String, current: Bool, now: Date) -> Bool {
        guard uniqueLogin != false, accessDenied != true, current, label == "wk", missingPair == "5h", uniqueWindow(label) != nil else { return false }
        let known = windows.filter { ["wk", "mo"].contains($0.label) }
        return Set(known.map(\.label)).count == known.count &&
            known.allSatisfy { $0.usable(at: now) && $0.usedPercent < 100 }
    }

    /// Measurement freshness, local activity and planning certainty are independent.
    func dialBurn(current: Bool, now: Date) -> Double {
        guard let burn, burn.isFinite else { return 0 }
        if let recentCallAt {
            guard DialActivity.isRecent(recentCallAt, at: now) else { return 0 }
        } else if !current { return 0 }
        return BurnMotion.clampedRatio(burn)
    }

    func displayPeriod(_ choice: String) -> String {
        // A missing selected model is not permission to silently switch to a broader quota.
        if choice == "5h", usesWeeklyQuotaOnly { return "wk" }
        if !choice.isEmpty { return choice }
        if windows.contains(where: { $0.label == "wk" }) { return "wk" }
        return peak?.label ?? ""
    }

    var dashboardID: String { vendor + "/" + id }
    static func tier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        // Never export a provider's arbitrary subscription string.
        let known = ["Free","Go","Plus","Pro","Pro 5x","Pro 20x","Max","Max 5x","Max 20x",
                     "Team","Business","Enterprise","Edu","Ultra","SuperGrok","SuperGrok Heavy","Premium","Premium+"]
        let value = raw.replacingOccurrences(of: "_", with: " ")
        if value.lowercased().replacingOccurrences(of: " ", with: "") == "promax" { return "Pro Max" }
        return known.first { $0.caseInsensitiveCompare(value) == .orderedSame }
    }
}

struct DashboardBook: Codable, Equatable {
    struct Folder: Codable, Identifiable, Equatable {
        var id = UUID()
        var name: String
    }
    struct Profile: Codable, Equatable {
        var folder: UUID?
        var tier = ""
        var passes: [ResetPass] = []
    }
    var folders = [Folder(name: String(localized: "Personal")), Folder(name: String(localized: "Work"))]
    var profiles: [String: Profile] = [:]
    /// Preserve weights saved in earlier local builds. Never infer weekly capacity from a plan name.
    var capacities: [String: Int] = [:]

    typealias Row = StatusExport.Account
    /// Saved in groups.json. Never change the format.
    static func key(_ vendor: VendorID, _ id: AccountID) -> String { vendor + "/" + id.short }
    func profile(_ row: Row) -> Profile { profiles[row.dashboardID] ?? Profile() }
    func folder(_ id: UUID?) -> Folder? { folders.first { $0.id == id } }
    /// The group an account key belongs to. Nil once that group was deleted.
    func group(of key: String) -> UUID? { folder(profiles[key]?.folder)?.id }
    /// Passes entered by hand replace the reported ones.
    func passes(_ key: String, reported: [ResetPass]?) -> (items: [ResetPass], manual: Bool) {
        let manual = profiles[key]?.passes ?? []
        return manual.isEmpty ? (reported ?? [], false) : (manual, true)
    }
    func tier(_ row: Row) -> String? {
        let value = profile(row).tier.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? row.plan : value
    }
    /// Name of a group choice. Nil is the unfiltered one.
    func groupName(_ id: UUID?) -> String { folder(id)?.name ?? String(localized: "All groups") }
    func folderName(_ row: Row) -> String { folderName(profile(row).folder) }
    /// Name of a group that accounts can be in. Nil collects the ones without a group.
    func folderName(_ id: UUID?) -> String { folder(id)?.name ?? String(localized: "Unassigned") }
    func capacityKey(_ row: Row, _ label: String) -> String? {
        guard let folder = profile(row).folder, let tier = tier(row) else { return nil }
        return [folder.uuidString, row.vendor, tier.lowercased(), label].map { "\($0.utf8.count):" + $0 }.joined()
    }
    // Published per-session ratios only. A generic Max subscription is ambiguous.
    // https://support.claude.com/en/articles/11049741-what-is-the-max-plan
    func sessionWeight(_ row: Row, label: String) -> Double? {
        guard row.vendor == "claude", label == "5h", profile(row).folder != nil else { return nil }
        switch tier(row) {
        case "Pro": return 1
        case "Max 5x": return 5
        case "Max 20x": return 20
        default: return nil
        }
    }

    mutating func remove(_ id: UUID) {
        folders.removeAll { $0.id == id }
        for key in profiles.keys where profiles[key]?.folder == id { profiles[key]?.folder = nil }
        capacities = capacities.filter { !$0.key.hasPrefix("36:" + id.uuidString) }
    }
    static func demo(_ export: StatusExport) -> Self {
        var book = Self()
        for row in export.accounts {
            book.profiles[row.dashboardID] = Profile(folder: book.folders[row.vendor == "codex" ? 0 : 1].id)
        }
        return book
    }
}

struct DashboardPlan {
    typealias Row = StatusExport.Account
    typealias Window = StatusExport.Window
    enum State: Equatable { case ready, full, incomplete }
    struct Entry: Identifiable {
        let row: Row
        var id: String { row.id }
        let window: Window?
        let state: State
        let deadline: Date?
        let capacity: Double?
        let blocked: Set<String>
        let fit: TaskFit
        var blockedNames: String { blocked.sorted().map(WorkForecast.windowName).joined(separator: ", ") }

        /// Arithmetic budget for the chosen window only, independent of past speed.
        func dailyPoints(at now: Date) -> String? {
            guard state == .ready, let window, let deadline,
                  deadline.timeIntervalSince(now) >= 86400 else { return nil }
            let points = Double(100 - window.usedPercent) * 86400 / deadline.timeIntervalSince(now)
            if points < 0.1 { return "<0.1" }
            return (floor(points * 10) / 10).formatted(.number.precision(.fractionLength(0...1)))
        }
    }
    enum Basis { case absolute, relative }
    let entries: [Entry]
    let basis: Basis?
    let used: Int?
    let label: String
    let now: Date
    let book: DashboardBook

    var recommendation: Entry? {
        entries.first { $0.fit.isLikely }
    }

    /// A known interruption takes priority over an unknown peer's history.
    var firstInterruption: Date? {
        entries.compactMap { entry -> Date? in
            if case .interruption(_, let date) = entry.fit { return date }
            return nil
        }.min()
    }

    init(book: DashboardBook, export: StatusExport, anchor: Row, label: String, now: Date,
         minutes: Int = 90, history: [String: QuotaHistory] = [:],
         session: DashboardSession = .init(), example: Bool = false) {
        self.label = label
        self.now = now
        self.book = book
        let folder = book.profile(anchor).folder
        // All is a navigation filter only. Unassigned accounts are never substitutes.
        let peers = export.accounts.filter {
            $0.vendor == anchor.vendor && !(label == "5h" && $0.usesWeeklyQuotaOnly) && ($0.id == anchor.id ||
                (folder != nil && book.profile($0).folder == folder))
        }
        let windows = peers.map { $0.uniqueWindow(label) }
        let absolute = windows.map { $0?.limit.flatMap { $0 > 0 ? Double($0) : nil } }
        let relative: [Double?] = peers.map { row in
            guard let key = book.capacityKey(row, label), let units = book.capacities[key],
                  (1...1000000).contains(units) else { return nil }
            return Double(units)
        }
        let hasAbsolute = !peers.isEmpty && !absolute.contains(nil)
        let automatic = peers.map { book.sessionWeight($0, label: label) }
        let comparable = relative.contains(nil) ? automatic : relative
        let hasRelative = !peers.isEmpty && !comparable.contains(nil)
        let weights = hasAbsolute ? absolute : comparable
        basis = hasAbsolute ? .absolute : hasRelative ? .relative : nil
        var list = [Entry]()
        var total = 0.0, consumed = 0.0
        var complete = true
        for (i, row) in peers.enumerated() {
            let window = windows[i]
            let current = row.uniqueLogin != false && row.current(at: now, generated: export.generatedAt)
            if current, let w = window, w.usable(at: now), let units = weights[i] {
                total += units
                consumed += units * Double(w.usedPercent) / 100
            } else { complete = false }

            let (state, full) = row.dashboardState(label: label, current: current, now: now)
            let date = state == .ready ? window?.resetAt :
                       state == .full ? full.compactMap(\.resetAt).max() : nil
            let fit = state == .ready ? TaskFit.assess(row, label: label, now: now, minutes: minutes,
                history: history[row.dashboardID], session: session, example: example) : .unknown
            list.append(Entry(row: row, window: window, state: state, deadline: date,
                              capacity: weights[i], blocked: Set(full.map(\.label)), fit: fit))
        }
        used = complete && total > 0 ? IslandGlance.percent(consumed / total) : nil
        // Fit first, then the earliest refresh and comparable remaining capacity.
        entries = list.sorted { a, b in
            if a.state != b.state { return a.state == .ready || b.state == .incomplete }
            if a.fit.order != b.fit.order { return a.fit.order < b.fit.order }
            if a.deadline != b.deadline { return (a.deadline ?? .distantFuture) < (b.deadline ?? .distantFuture) }
            if hasRelative || hasAbsolute {
                let x = (a.capacity ?? 0) * Double(100 - (a.window?.usedPercent ?? 100))
                let y = (b.capacity ?? 0) * Double(100 - (b.window?.usedPercent ?? 100))
                if x != y { return x > y }
            }
            return false
        }
    }

    struct Ticket: Identifiable {
        var entry: Entry
        var pass: ResetPass
        var manual: Bool
        var id: String { entry.id + pass.id.uuidString }
    }
    var tickets: [Ticket] {
        entries.flatMap { e in
            let passes = book.passes(e.row.dashboardID, reported: e.row.passes)
            return passes.items.filter { $0.count > 0 }.map { Ticket(entry: e, pass: $0, manual: passes.manual) }
        }.sorted { ($0.pass.expiry ?? .distantFuture) < ($1.pass.expiry ?? .distantFuture) }
    }
    func advice(_ ticket: Ticket) -> String {
        let pass = ticket.pass, e = ticket.entry
        if let expiry = pass.expiry, expiry <= now { return String(localized: "Expired") }
        if pass.unavailable || pass.scope == .unknown || pass.expiry == nil || e.state == .incomplete {
            return String(localized: "Check terms and readings")
        }
        if pass.scope == .fable && label != "Fable" { return String(localized: "Select Fable to plan") }
        if e.state == .ready { return String(localized: "Save until a limit is reached") }
        if (pass.scope == .fable && e.blocked != ["Fable"]) ||
            (pass.scope == .common && !e.blocked.isSubset(of: ["5h","wk"])) {
            return String(localized: "Other limits still block use")
        }
        if entries.contains(where: { $0.state == .ready && !$0.fit.atRisk }) { return String(localized: "Use spare capacity first") }
        if let date = e.deadline, date.timeIntervalSince(now) <= 1800, date < (pass.expiry ?? now) {
            return String(localized: "Wait for the scheduled reset")
        }
        if pass.scope == .all && e.blocked == ["Fable"] &&
            tickets.contains(where: { $0.entry.id == e.id && $0.pass.scope == .fable &&
                !$0.pass.unavailable && ($0.pass.expiry ?? .distantPast) > now &&
                ($0.pass.expiry ?? .distantFuture) <= (pass.expiry ?? .distantPast) }) {
            return String(localized: "Keep this pass. Check Fable passes first.")
        }
        return String(localized: "If urgent, check redemption before expiry")
    }
}
