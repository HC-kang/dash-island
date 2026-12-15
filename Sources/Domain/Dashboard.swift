import Foundation

/// The needle is a smoothed rate. A colored card requires separate,
/// timestamped evidence. An API increase does not establish a call time.
enum DialActivity: Equatable {
    case quiet, call, increase

    static func signal(call: Date?, increase: Date?, at now: Date) -> Self {
        if let call, (0..<180).contains(now.timeIntervalSince(call)) { return .call }
        if let increase, (0..<180).contains(now.timeIntervalSince(increase)) { return .increase }
        return .quiet
    }

    static func quietPeer(verified: Date?, call: Date?, increase: Date?, at now: Date) -> Bool {
        [verified, call, increase].compactMap { $0 }.allSatisfy { now.timeIntervalSince($0) >= 180 }
    }

    var label: String? {
        switch self {
        case .quiet: return nil
        case .call: return String(localized: "Recent local activity")
        case .increase: return String(localized: "Recent usage increase")
        }
    }
}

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
}

extension StatusExport.Account {
    func workWindows(_ label: String) -> [StatusExport.Window] {
        windows.filter { $0.label == label || (vendor != "agy" && ["5h", "wk", "mo"].contains($0.label)) }
    }

    func dashboardState(label: String, current: Bool, now: Date) -> (DashboardPlan.State, [StatusExport.Window]) {
        guard uniqueLogin != false, accessDenied != true else { return (.incomplete, []) }
        let relevant = workWindows(label)
        let reliable = current && relevant.contains(where: { $0.label == label }) && missingPair == nil &&
            Set(relevant.map(\.label)).count == relevant.count &&
            relevant.allSatisfy { $0.cached != true && $0.blocked != true && ($0.resetAt ?? .distantPast) > now }
        let full = relevant.filter { $0.usedPercent == 100 }
        let confirmed = full.filter { w in
            current && w.cached != true && w.blocked != true && (w.resetAt ?? .distantPast) > now &&
                relevant.filter { $0.label == w.label }.count == 1
        }
        let state: DashboardPlan.State = !confirmed.isEmpty ? .full : reliable ? .ready : .incomplete
        return (state, confirmed)
    }

    var usesWeeklyQuotaOnly: Bool {
        ((vendor == "claude" && claudeWeeklyOnly == true) ||
         (vendor == "codex" && codexWeeklyOnly == true)) &&
            windows.contains { $0.label == "wk" } && !windows.contains { $0.label == "5h" }
    }

    var missingPair: String? {
        guard ["codex", "claude"].contains(vendor), !usesWeeklyQuotaOnly else { return nil }
        return ["5h","wk"].first { key in !windows.contains { $0.label == key } }
    }

    /// The common short window may be absent on an otherwise current weekly
    /// report. This supports a conditional weekly estimate, never a work recommendation.
    func weeklyOnlyForecast(label: String, current: Bool, now: Date) -> Bool {
        guard uniqueLogin != false, accessDenied != true, current, label == "wk", missingPair == "5h", windows.filter({ $0.label == label }).count == 1 else { return false }
        let known = windows.filter { ["wk", "mo"].contains($0.label) }
        return Set(known.map(\.label)).count == known.count &&
            known.allSatisfy { $0.cached != true && $0.blocked != true && $0.usedPercent < 100 && ($0.resetAt ?? .distantPast) > now }
    }

    /// Measurement freshness, local activity and planning certainty are independent.
    func dialBurn(current: Bool, now: Date) -> Double {
        guard let burn, burn.isFinite else { return 0 }
        if let recentCallAt {
            guard (0..<180).contains(now.timeIntervalSince(recentCallAt)) else { return 0 }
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
    func profile(_ row: Row) -> Profile { profiles[row.dashboardID] ?? Profile() }
    func tier(_ row: Row) -> String? {
        let value = profile(row).tier.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? row.plan : value
    }
    func folderName(_ row: Row) -> String {
        folders.first { $0.id == profile(row).folder }?.name ?? String(localized: "Unassigned")
    }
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
        entries.first { if case .likely = $0.fit { return true }; return false }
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
        let windows = peers.map { row -> Window? in
            let matches = row.windows.filter { $0.label == label }
            return matches.count == 1 ? matches.first : nil
        }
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
            if current, let w = window, w.cached != true, w.blocked != true, let reset = w.resetAt,
               reset > now, let units = weights[i] {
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
            let manual = book.profile(e.row).passes
            let items = manual.isEmpty ? e.row.passes ?? [] : manual
            return items.filter { $0.count > 0 }.map { Ticket(entry: e, pass: $0, manual: !manual.isEmpty) }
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
