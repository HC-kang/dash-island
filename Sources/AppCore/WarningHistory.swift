import Combine
import Foundation
import UserNotifications

@MainActor
final class WarningHistory: ObservableObject {
    static let shared = WarningHistory()
    private static let key = "DashIsland.warningHistory"
    enum Access { case checking, undecided, off, quiet, on }
    @Published private(set) var access = Access.checking
    @Published private(set) var records: [WarningReceipt]
    @Published private(set) var test: WarningReceipt?
    private let defaults: UserDefaults
    private var watches = [String: WarningWatch]()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([WarningReceipt].self, from: $0) } ?? []
        records = WarningReceipt.recent(saved, now: Date())
        if saved != records { save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.key) }
    }

    func begin(_ id: String, signal: PlanningSignal, widget: WidgetViewModel?, initial: WarningReceipt.State = .requesting) {
        guard signal.source != nil, signal.out != nil else { return }
        let now = Date()
        // A denied permission is retried. Don't fill the history with retries.
        if initial == .blocked, let last = records.last, last.state == .blocked,
           now.timeIntervalSince(last.sent) < 3600 { return }
        let row = WarningReceipt(id: id, sent: now, early: signal.kind == .prepare,
                                 state: initial)
        records = WarningReceipt.recent(records + [row], now: now)
        if initial == .requesting, let widget { watches[id] = WarningWatch(signal, widget: widget, now: now) }
        save()
    }

    func mark(_ id: String, _ state: WarningReceipt.State, delivery: Date? = nil) {
        if id == test?.id {
            test?.record(state, delivery: delivery)
        } else if let i = records.firstIndex(where: { $0.id == id }) {
            records[i].record(state, delivery: delivery)
            if state == .failed { watches[id] = nil }
            save()
        }
    }

    func observe(_ widgets: [WidgetViewModel], now: Date) {
        if let first = records.first, now.timeIntervalSince(first.sent) >= 7 * 86400 {
            records = WarningReceipt.recent(records, now: now)
            save()
        }
        guard !watches.isEmpty else { return }
        for (id, var watch) in watches {
            guard let i = records.firstIndex(where: { $0.id == id }),
                  let widget = widgets.first(where: { $0.id == watch.account }),
                  let account = AccountStore.shared.accounts.first(where: { $0.id == watch.account }) else {
                watches[id] = nil
                continue
            }
            let login = account.lastAuthenticatedAt ?? account.createdAt
            switch watch.observe(widget, login: login, now: now) {
            case .waiting: watches[id] = watch
            case .stop: watches[id] = nil
            case .full(let date):
                records[i].full = date
                followUp(id: id, watch: watch, full: date)
                watches[id] = nil
                save()
            }
        }
    }

    func report(_ id: String, _ feedback: WarningReceipt.Feedback?) {
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].canReport else { return }
        records[i].feedback = feedback
        save()
    }

    /// No new quota polls. Make at most one local, bounded read after the
    /// observation interval, and discard results on login or group changes.
    private func followUp(id: String, watch: WarningWatch, full: Date) {
        guard let backup = watch.backup, let group = watch.group,
              ["codex","claude"].contains(watch.vendor) else { return }
        let end = min(watch.reset, full.addingTimeInterval(600))
        Task { @MainActor in
            let delay = max(0, min(601, end.timeIntervalSinceNow + 1))
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, PreferencesStore.shared.planningAlerts else { return }
            await reconcile()
            @MainActor func member(_ key: AccountID) -> Account? {
                let store = DashboardStore.shared
                guard let account = AccountStore.shared.accounts.first(where: { $0.id == key }),
                      account.vendorID == watch.vendor,
                      (account.lastAuthenticatedAt ?? account.createdAt) <= watch.issued,
                      UsageOrchestrator.shared.widgets.first(where: { $0.id == key })?.uniqueLogin == true,
                      !store.readError, store.book.folders.contains(where: { $0.id == group }),
                      store.book.profiles[watch.vendor + "/" + key.short]?.folder == group else { return nil }
                return account
            }
            DashboardStore.shared.reload()
            guard let row = records.first(where: { $0.id == id }), row.canReport, let delivered = row.delivered,
                  let source = member(watch.account), let target = member(backup) else { return }
            let check = ContinuityCheck(source: source, target: target, issued: watch.issued,
                                        delivered: delivered, full: full, reset: watch.reset)
            let root = CredentialStore.appSupportURL
            let result = await Task.detached(priority: .utility) { check.read(root: root, now: Date()) }.value
            DashboardStore.shared.reload()
            guard PreferencesStore.shared.planningAlerts, let result, let i = records.firstIndex(where: { $0.id == id }),
                  member(watch.account) == source, member(backup) == target else { return }
            records[i].continuation = result
            save()
        }
    }

    func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            access = settings.alertSetting == .enabled && settings.alertStyle != .none ? .on : .quiet
        case .notDetermined: access = .undecided
        default: access = .off
        }
        await reconcile()
    }

    private func reconcile() async {
        guard test != nil || records.contains(where: { $0.state == .accepted || $0.state == .requesting }) else { return }
        let items = await UNUserNotificationCenter.current().deliveredNotifications()
        for item in items {
            let id = item.request.identifier
            guard (id == test?.id && test?.delivered == nil) ||
                    records.contains(where: { $0.id == id && $0.delivered == nil }) else { continue }
            mark(id, .delivered, delivery: item.date)
        }
    }

    /// One delayed check per batch. No timer or background polling.
    func checkLater() async {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await reconcile()
    }

    func sendTest() async {
        guard test?.state != .requesting else { return }
        let id = UUID().uuidString
        if let prior = test?.id {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [prior])
        }
        test = WarningReceipt(id: id, sent: Date(), early: false)
        await refresh()
        if access == .undecided {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                await refresh()
            } catch { mark(id, .failed); return }
        }
        guard access == .on || access == .quiet else { mark(id, .blocked); return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Dash Island notification test")
        content.body = String(localized: "This is a test of notification delivery.")
        content.userInfo = ["warningTest": true]
        do {
            try await UNUserNotificationCenter.current().add(.init(identifier: id, content: content, trigger: nil))
            mark(id, .accepted)
            await checkLater()
        } catch { mark(id, .failed) }
    }
}
