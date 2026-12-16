import Combine
import Foundation
import UserNotifications

/// Watches widget updates and posts macOS notifications for threshold crossings,
/// window resets after a warning, and accounts that need sign-in. Policy lives in
/// `AlertEngine` (pure); this type only remembers state and delivers.
@MainActor
final class AlertCenter {
    static let shared = AlertCenter()

    private static let memoryKey = "DashIsland.alertMemory"
    private static let sentKey = "DashIsland.planningSent"
    private var sent: [String: Date]
    private let defaults: UserDefaults
    private var memory: [String: AlertMemory]
    private var cancellable: AnyCancellable?
    private var retryAfter = [String: Date]()
    private var routes = [String: PlanningSignal]()

    func destination(for request: String, source: AccountID) -> AccountID {
        let store = DashboardStore.shared
        store.reload()
        guard let signal = routes.removeValue(forKey: request),
              signal.source == source, !store.readError, let issued = signal.issued,
              [source,signal.target].allSatisfy({ id in
                  guard let account = AccountStore.shared.accounts.first(where: { $0.id == id }) else { return false }
                  return (account.lastAuthenticatedAt ?? account.createdAt) <= issued
              }) else { return source }
        return signal.destination(in: UsageOrchestrator.shared.widgets, book: store.book, now: Date()) ?? source
    }


    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sent = defaults.dictionary(forKey: Self.sentKey) as? [String: Date] ?? [:]
        memory = (defaults.data(forKey: Self.memoryKey))
            .flatMap { try? JSONDecoder().decode([String: AlertMemory].self, from: $0) } ?? [:]
    }

    func start() {
        cancellable = UsageOrchestrator.shared.$widgets
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] in self?.evaluate($0) }
    }

    func enablePlanning() {
        Task {
            let authorized = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            if authorized == true { evaluate(UsageOrchestrator.shared.widgets) }
        }
    }

    func evaluate(_ widgets: [WidgetViewModel]) {
        WarningHistory.shared.observe(widgets, now: Date())
        var recovered = Set<AccountID>()
        let originalMemory = memory
        var alerts: [(AccountID, UsageAlert, PlanningSignal?)] = []
        routes = routes.filter { ($0.value.out ?? .distantPast) > Date() }
        var live = Set<String>()
        for w in widgets where !w.isAwaitingFirstSample {
            let service = VendorRegistry.adapter(for: w.vendorID)?.displayName ?? "Dash Island"
            let authKey = "\(w.id.uuidString)|auth"
            live.insert(authKey)
            // Not `health == .error`: a vendor outage or a parse error is red too.
            // That sent a sign-in alert to all six Claude accounts at once while
            // their fetches were ok (2026-11-17 22:48).
            let (signIn, signInMemory) = AlertEngine.signIn(account: service, needsSignIn: w.needsReauth,
                                                            memory: memory[authKey])
            memory[authKey] = signInMemory
            if let signIn { alerts.append((w.id, signIn, nil)) }

            guard let s = w.usageSnapshot, s.error == nil else { continue }
            let stale = w.readingIssue(at: Date()) != nil
            for window in ([s.primary] + [s.secondary, s.tertiary].compactMap { $0 } + s.extras) where window.isReported {
                let key = "\(w.id.uuidString)|\(window.displayLabel)"
                live.insert(key)
                if stale { continue }
                let (alert, next) = AlertEngine.usage(account: service, window: window.displayLabel,
                                                      used: window.usedFraction, resetAt: window.resetAt,
                                                      memory: memory[key])
                if case .recovered = alert, s.ownWindows.contains(window) { recovered.insert(w.id) }
                memory[key] = next
                if let alert { alerts.append((w.id, alert, nil)) }
            }
        }
        // Removed accounts and vanished windows drop out, so the memory stays bounded.
        memory = memory.filter { live.contains($0.key) }
        if originalMemory != memory, let data = try? JSONEncoder().encode(memory) { defaults.set(data, forKey: Self.memoryKey) }
        let prefs = PreferencesStore.shared
        if !prefs.alertNotifications { alerts.removeAll() }
        if prefs.planningAlerts {
            let now = Date()
            let before = sent
            retryAfter = retryAfter.filter { $0.value > now }
            sent = sent.filter { $0.value > now }
            for id in recovered {
                sent = sent.filter { !$0.key.hasPrefix("risk/\(id)/") && !$0.key.hasPrefix("prepare/\(id)/") }
            }
            let store = DashboardStore.shared
            let signals = PlanningSignal.evaluate(widgets, book: store.readError ? DashboardBook() : store.book,
                                                  now: now, recovered: recovered)
            for signal in signals {
                if retryAfter[signal.key] != nil || signal.suppressed(by: sent, now: now) { continue }
                guard let target = widgets.first(where: { $0.id == signal.target }) else { continue }
                if signal.kind == .recovered && prefs.alertNotifications { continue }
                let service = VendorRegistry.adapter(for: target.vendorID)?.displayName ?? "Dash Island"
                alerts.append((signal.source ?? target.id, .planning(service: service, message: signal.message(at: now)), signal))
                sent[signal.key] = signal.until
            }
            if before != sent { defaults.set(sent, forKey: Self.sentKey) }
        }
        guard !alerts.isEmpty else { return }
        // Labels can be e-mail addresses: log the kind and the short id only.
        for (id, alert, _) in alerts { Log.poll.info("alert kind=\(alert.kind) account=\(id.short)") }
        deliver(alerts)
    }

    private func retry(_ signal: PlanningSignal?) {
        guard let signal, sent[signal.key] == signal.until else { return }
        // Don't spin on delivery failures during a burst of widget updates.
        sent[signal.key] = min(signal.until, Date().addingTimeInterval(60))
        retryAfter[signal.key] = sent[signal.key]
        defaults.set(sent, forKey: Self.sentKey)
    }

    private func deliver(_ alerts: [(AccountID, UsageAlert, PlanningSignal?)]) {
        let center = UNUserNotificationCenter.current()
        Task { @MainActor in
            let history = WarningHistory.shared
            let settings = await center.notificationSettings()
            let permitted: Bool?
            if settings.authorizationStatus == .notDetermined {
                permitted = try? await center.requestAuthorization(options: [.alert, .sound])
            } else {
                permitted = [.authorized, .provisional].contains(settings.authorizationStatus)
            }
            guard permitted == true else {
                for (_, _, signal) in alerts {
                    if let signal, PreferencesStore.shared.planningAlerts {
                        history.begin(UUID().uuidString, signal: signal, widget: nil,
                                      initial: permitted == nil ? .failed : .blocked)
                    }
                    retry(signal)
                }
                return
            }
            var verify = false
            for (id, alert, signal) in alerts {
                let requestID = UUID().uuidString
                if let signal, signal.out != nil {
                    let widgets = UsageOrchestrator.shared.widgets
                    let store = DashboardStore.shared
                    store.reload()
                    let book = store.readError ? DashboardBook() : store.book
                    guard PreferencesStore.shared.planningAlerts,
                          signal.stillCurrent(in: widgets, book: book, now: Date(), login: { key in
                              guard let row = AccountStore.shared.accounts.first(where: { $0.id == key }) else { return nil }
                              return row.lastAuthenticatedAt ?? row.createdAt
                          }) else {
                        retry(signal)
                        continue
                    }
                    routes[requestID] = signal
                    history.begin(requestID, signal: signal, widget: widgets.first { $0.id == id })
                }
                let content = UNMutableNotificationContent()
                content.userInfo = ["account": id.uuidString]
                if signal?.source != nil { content.userInfo["risk"] = true }
                content.title = alert.title
                content.body = alert.body
                if case .crossed(_, _, _, true) = alert { content.sound = .default }
                if case .signIn = alert { content.sound = .default }
                let request = UNNotificationRequest(identifier: requestID, content: content, trigger: nil)
                do {
                    try await center.add(request)
                    if signal?.out != nil {
                        history.mark(requestID, .accepted)
                        verify = true
                    }
                } catch {
                    if signal?.out != nil { history.mark(requestID, .failed) }
                    routes[requestID] = nil
                    retry(signal)
                    Log.app.warn("notification failed error=\(error.localizedDescription)")
                }
            }
            if verify { await history.checkLater() }
        }
    }
}
