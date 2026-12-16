import Foundation

/// Anonymous local history. An accepted request is not proof of presentation.
/// A click can precede the completion of add(), or remove the system entry.
struct WarningReceipt: Identifiable, Equatable, Codable {
    enum State: String, Codable { case requesting, blocked, failed, accepted, delivered, opened }
    let id: String
    let sent: Date
    let early: Bool
    var state = State.requesting
    var delivered: Date?
    var full: Date?
    enum Continuation: String, Codable { case across, after }
    enum Feedback: String, Codable { case helped, interrupted, unrelated }
    var continuation: Continuation?
    var feedback: Feedback?
    var canReport: Bool {
        guard let delivered, let full else { return false }
        return delivered < full && (state == .delivered || state == .opened)
    }

    mutating func record(_ event: State, delivery: Date? = nil) {
        if let delivery, delivery >= sent, delivered == nil { delivered = delivery }
        switch event {
        case .opened: state = .opened
        case .delivered: if state != .opened { state = .delivered }
        default: if state == .requesting { state = event }
        }
    }

    static func recent(_ rows: [Self], now: Date) -> [Self] {
        Array(rows.filter { (0..<7 * 86400).contains(now.timeIntervalSince($0.sent)) }.suffix(32))
    }
}

/// Match a later measurement only while the app is running. Never persist
/// account, plan, window identifiers or an inferred time of exhaustion.
struct WarningWatch {
    let account: AccountID
    let backup: AccountID?
    let group: UUID?
    let vendor: String
    let window: String
    let reset: Date
    let plan: String?
    let limit: Int64?
    let issued: Date
    let start: Date
    var previous: Double
    var expires: Date { min(reset, start.addingTimeInterval(7200)) }

    init?(_ signal: PlanningSignal, widget: WidgetViewModel, now: Date) {
        guard signal.source == widget.id, let label = signal.window, let issued = signal.issued, issued <= now,
              widget.uniqueLogin == true, widget.readingIssue(at: now) == nil,
              let snapshot = widget.usageSnapshot else { return nil }
        let matches = snapshot.ownWindows.filter { $0.displayLabel == label }
        guard matches.count == 1, let w = matches.first, w.isReported, w.cached != true,
              w.accessBlocked != true, w.resetAt == signal.until, (0..<1).contains(w.usedFraction) else { return nil }
        account = widget.id
        backup = signal.kind == .switchSoon ? signal.target : nil
        group = signal.groupID
        vendor = widget.vendorID
        window = label
        reset = signal.until
        plan = snapshot.plan
        limit = w.limitTokens
        self.issued = issued
        start = now
        previous = w.usedFraction
    }

    enum Result: Equatable { case waiting, stop, full(Date) }

    mutating func observe(_ widget: WidgetViewModel, login: Date, now: Date) -> Result {
        guard widget.id == account, widget.vendorID == vendor, login <= issued,
              widget.uniqueLogin == true, now < expires, !widget.needsReauth,
              !widget.identityMismatch else { return .stop }
        guard widget.readingIssue(at: now) == nil, let snapshot = widget.usageSnapshot,
              snapshot.fetchedAt > start else { return .waiting }
        let matches = snapshot.ownWindows.filter { $0.displayLabel == window }
        guard matches.count == 1, let w = matches.first, w.isReported, w.cached != true,
              w.accessBlocked != true, snapshot.plan == plan, w.limitTokens == limit,
              let next = w.resetAt, DashboardTrend.sameReset(reset, next, vendor: vendor, label: window,
                  observed: now, tolerance: 1), (previous...1).contains(w.usedFraction) else { return .stop }
        previous = w.usedFraction
        return w.usedFraction == 1 ? .full(snapshot.fetchedAt) : .waiting
    }
}
