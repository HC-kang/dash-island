import Foundation
import Combine
import UserNotifications

/// A watch starts only on request. It follows one account, never switches
/// sessions, and never schedules a speculative future system notification.
struct WorkWatch: Equatable {
    let id: AccountID
    let end: Date
    let minutes: Int
    let model: String?
    struct Warning: Hashable { let window: String; let reset: Date }
    var warned: Set<Warning> = []
    var waitingUntil: Date?
    var resetOnly = false

    private mutating func newWarning(_ name: String, reset: Date, vendor: String, at now: Date) -> Bool {
        if warned.contains(where: {
            $0.window == name && DashboardTrend.sameReset($0.reset, reset, vendor: vendor, label: name,
                                                         observed: now, tolerance: vendor == "claude" ? 1 : 0)
        }) { return false }
        return warned.insert(Warning(window: name, reset: reset)).inserted
    }

    enum Event: Equatable {
        case danger, recovered

        func applies(to forecast: WorkForecast) -> Bool {
            switch (self, forecast) {
            case (.danger, .risk), (.danger, .full), (.recovered, .room), (.recovered, .hold(.samples)),
                 (.recovered, .hold(.reset)): return true
            default: return false
            }
        }
    }

    mutating func update(_ widget: WidgetViewModel, now: Date) -> Event? {
        guard widget.id == id, now < end, widget.readingIssue(at: now) == nil,
              let snapshot = widget.usageSnapshot else { return nil }
        let forecast = widget.forecast(minutes: minutes, now: now, model: model, deadline: end)
        switch forecast {
        case .full(let window, let reset):
            guard let reset else { return nil }
            waitingUntil = max(reset, waitingUntil ?? reset)
            guard !resetOnly, newWarning(window, reset: reset, vendor: widget.vendorID, at: now) else { return nil }
            return .danger
        case .hold(let reason) where reason != .samples && reason != .reset:
            return nil
        default:
            // A correction within the exhausted window cannot signal a reset.
            // The forecast already requires every selected window to reset after now.
            if let boundary = waitingUntil, snapshot.fetchedAt >= boundary {
                waitingUntil = nil
                return .recovered
            }
            if !resetOnly, case .risk(let window, _, let reset) = forecast,
               newWarning(window, reset: reset, vendor: widget.vendorID, at: now) { return .danger }
            return nil
        }
    }
}

@MainActor
final class WorkMonitor: ObservableObject {
    static let shared = WorkMonitor()
    @Published private(set) var watches: [AccountID: WorkWatch] = [:]
    @Published private(set) var denied = false
    struct Notice {
        let event: WorkWatch.Event
        let minutes: Int
        let model: String?
        let date: Date
    }
    @Published private(set) var events: [AccountID: Notice] = [:]
    private var updates: AnyCancellable?

    func start() {
        updates = UsageOrchestrator.shared.$widgets.receive(on: RunLoop.main).sink { [weak self] widgets in
            self?.evaluate(widgets, now: Date())
        }
    }

    func toggle(_ widget: WidgetViewModel, minutes: Int, model: String?, now: Date) {
        let id = widget.id
        if let watch = watches[id], watch.end > now { stop(id); return }
        let forecast = widget.forecast(minutes: minutes, now: now, model: model)
        if case .hold = forecast { return }
        let end: Date
        let waiting: Date?
        if case .full(_, let reset) = forecast {
            guard let reset else { return }
            end = reset.addingTimeInterval(3600)
            waiting = reset
        } else {
            end = now.addingTimeInterval(TimeInterval(minutes * 60))
            waiting = nil
        }
        events[id] = nil
        watches[id] = WorkWatch(id: id, end: end, minutes: minutes, model: model, waitingUntil: waiting, resetOnly: waiting != nil)
        Task {
            let center = UNUserNotificationCenter.current()
            denied = (try? await center.requestAuthorization(options: [.alert, .sound])) != true
        }
    }

    func stop(_ id: AccountID) {
        watches[id] = nil
        events[id] = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
        center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }

    private func evaluate(_ widgets: [WidgetViewModel], now: Date) {
        for (id, notice) in events {
            guard let widget = widgets.first(where: { $0.id == id }), now.timeIntervalSince(notice.date) <= WorkForecast.maxAge,
                  widget.readingIssue(at: now) == nil else { events[id] = nil; continue }
            if notice.event == .recovered, !notice.event.applies(to: widget.forecast(minutes: notice.minutes, now: now, model: notice.model)) {
                events[id] = nil
            }
        }
        for (id, var watch) in watches {
            guard let w = widgets.first(where: { $0.id == id }), !w.identityMismatch, !w.needsReauth,
                  watch.end > now else { stop(id); continue }
            let event = watch.update(w, now: now)
            if watches[id] != watch { watches[id] = watch }
            guard let event else { continue }
            if event == .recovered && watch.resetOnly { watches[id] = nil }
            events[id] = Notice(event: event, minutes: watch.minutes, model: watch.model, date: now)
            let content = UNMutableNotificationContent()
            content.userInfo = ["account": id.uuidString]
            content.title = "Dash Island"
            content.body = event == .danger ? String(localized: "A limit may interrupt your task.") :
                String(localized: "Usage is below the limit again.")
            let request = UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if error != nil { Log.app.warn("work notification delivery failed") }
            }
        }
    }
}
