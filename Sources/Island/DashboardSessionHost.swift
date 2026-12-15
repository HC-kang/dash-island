#if ISLAND_SPLIT
import AppKit
import Combine

/// The app owns polling, notifications and credentials. Only window state
/// and scoped refresh requests cross the private, inherited socket.
private enum ViewMessage: Codable, Sendable {
    case ready, shown, closing, groupsSaved, sync
    case show(DashboardDestination)
    case focus(UUID?)
    case preferences(ViewPreferences)
    case login(Bool), refreshAll, quit
    case toggleFeed(Bool)
    case refresh(UUID, Set<String>, Bool)
    case refreshed(UUID, Bool, Int)
    case state(ViewState)
}

// The helper never registers itself for login or requests notification access.
// Read once when it connects, then send preference edits back to the owner.
struct ViewPreferences: Codable, Sendable, Equatable {
    let base, accent, mode, currency, ears, display: String
    let rim, alerts, planning: Bool
    let vendors: [String]

    @MainActor init() {
        let p = PreferencesStore.shared
        base = p.baseTone.rawValue
        accent = p.rimAccent.rawValue
        mode = p.displayMode.rawValue
        currency = p.displayCurrency.rawValue
        ears = p.glanceEarsMode.rawValue
        display = TargetDisplayStore.shared.choice.rawValue
        rim = p.glanceRim
        alerts = p.alertNotifications
        planning = p.planningAlerts
        vendors = p.glanceTotalVendors
    }

    @MainActor func apply() {
        let p = PreferencesStore.shared
        if let v = PreferencesStore.BaseTone(rawValue: base), p.baseTone != v { p.baseTone = v }
        if let v = PreferencesStore.RimAccent(rawValue: accent), p.rimAccent != v { p.rimAccent = v }
        if let v = PreferencesStore.DisplayMode(rawValue: mode), p.displayMode != v { p.displayMode = v }
        if let v = CurrencyDisplay.Currency(rawValue: currency), p.displayCurrency != v { p.displayCurrency = v }
        if let v = IslandGlance.EarsMode(rawValue: ears), p.glanceEarsMode != v { p.glanceEarsMode = v }
        if TargetDisplayStore.shared.choice.rawValue != display { TargetDisplayStore.shared.choice = .init(rawValue: display) }
        if p.glanceRim != rim { p.glanceRim = rim }
        if p.alertNotifications != alerts { p.alertNotifications = alerts }
        if p.glanceTotalVendors != vendors { p.glanceTotalVendors = vendors }
        if p.planningAlerts != planning {
            p.planningAlerts = planning
            if planning && !DashboardSessionHost.isView { AlertCenter.shared.enablePlanning() }
        }
    }
}

private struct ViewState: Codable, Sendable {
    var preferences: ViewPreferences
    var login: Bool
    var feed: Bool
    var latest: Date?
    var checked: Date?
    var failed: Bool
    var denied: Bool
    var offers: [String: [ResetPass]]
}

/// One ordered writer per socket. A blocked or broken helper must not
/// stall the notch's event loop. shutdown wakes a pending read on either end.
private final class ViewLink: @unchecked Sendable {
    let fd: Int32
    let writer = DispatchQueue(label: "island.dashboard.write")
    init(_ fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
    }
    deinit { close(fd) }
    func stop() { shutdown(fd, SHUT_RDWR) }
    func send(_ message: ViewMessage) {
        writer.async { [self] in
            guard let data = try? JSONEncoder().encode(message), data.withUnsafeBytes({ raw in
                island_write(fd, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
            }) == 0 else { stop(); return }
        }
    }
    func listen(_ handle: @escaping @MainActor @Sendable (ViewMessage?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = buffer.withUnsafeMutableBufferPointer { island_read(fd, $0.baseAddress, $0.count) }
                guard count > 0, let packet = try? JSONDecoder().decode(ViewMessage.self, from: Data(buffer.prefix(Int(count)))) else { break }
                DispatchQueue.main.async { handle(packet) }
            }
            stop()
            DispatchQueue.main.async { handle(nil) }
        }
    }
}

@MainActor
final class DashboardSessionHost {
    static let shared = DashboardSessionHost()
    static let isView = Bundle.main.bundleIdentifier == "dev.dashisland.View"
    private var link: ViewLink?
    private var ready = false
    private var shown = false
    private var localWindow = false
    #if ISLAND_COMPARE
    var connected: Bool { link != nil }
    #endif
    private var subscriptions: Set<AnyCancellable> = []
    private var pending: [UUID: CheckedContinuation<(Bool, Int), Never>] = [:]
    private(set) var offers: [String: [ResetPass]] = [:]

    private var destination = DashboardDestination.overview

    func open(_ destination: DashboardDestination = .overview) {
        self.destination = destination
        if Self.isView { UsageOverviewWindow.shared.present(destination); return }
        if localWindow, UsageOverviewWindow.shared.window?.contentViewController != nil {
            UsageOverviewWindow.shared.present(destination)
            return
        }
        localWindow = false
        if let link {
            if ready { link.send(.show(destination)) }
            return
        }
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/IslandView.app/Contents/MacOS/IslandView")
        let fd = url.withUnsafeFileSystemRepresentation { island_start_view($0) }
        guard fd >= 0 else { fallback(); return }
        let connection = ViewLink(fd)
        link = connection
        ready = false
        connection.listen { [weak connection] packet in
            guard let connection, self.link === connection else { return }
            guard let packet else {
                let failed = !self.shown
                self.disconnect()
                if failed { self.fallback() }
                return
            }
            self.receiveInIsland(packet, connection)
        }
        Task { [weak connection] in
            try? await Task.sleep(for: .seconds(6))
            guard let connection, self.link === connection, !self.shown else { return }
            self.disconnect()
            self.fallback()
        }
    }

    private func fallback() {
        localWindow = true
        Log.app.warn("Dashboard helper unavailable, using local window")
        UsageOverviewWindow.shared.present(destination)
    }

    private func disconnect() {
        link?.stop()
        link = nil
        subscriptions.removeAll()
        DashboardStore.shared.reload()
        ready = false
        shown = false
    }

    private func receiveInIsland(_ message: ViewMessage, _ connection: ViewLink) {
        let store = DashboardStore.shared
        switch message {
        case .ready where !ready:
            ready = true
            sendState()
            store.$focus.removeDuplicates().sink { [weak connection] in connection?.send(.focus($0)) }
                .store(in: &subscriptions)
            let sources = [GlobalResetFeed.shared.objectWillChange, PreferencesStore.shared.objectWillChange,
                           LimitResetCenter.shared.objectWillChange]
            Publishers.MergeMany(sources).debounce(for: .milliseconds(40), scheduler: RunLoop.main)
                .sink { [weak self] in self?.sendState() }.store(in: &subscriptions)
            connection.send(.show(destination))
        case .shown: shown = true
        case .closing:
            disconnect()
        case .groupsSaved: store.reload()
        case .focus(let id):
            store.reload()
            if id == nil || store.book.folders.contains(where: { $0.id == id }) { store.focus = id }
        case .toggleFeed(let enabled): GlobalResetFeed.shared.set(enabled)
        case .preferences(let change): change.apply()
        case .login(let value):
            LaunchAtLoginStore.shared.setEnabled(value)
            sendState()
        case .refreshAll: UsageOrchestrator.shared.refresh()
        case .quit: NSApp.terminate(nil)
        case .sync: sendState()
        case let .refresh(id, scope, manual):
            guard scope.count <= AccountStore.maxAccounts else { return }
            Task { [weak connection] in
                let reply = await Self.refreshHere(scope, manual: manual)
                connection?.send(.refreshed(id, reply.0, reply.1))
            }
        default: break
        }
    }

    private func sendState() {
        let feed = GlobalResetFeed.shared
        let now = Date()
        var passes: [String: [ResetPass]] = [:]
        for w in UsageOrchestrator.shared.widgets where !w.identityMismatch {
            passes[w.vendorID + "/" + w.id.short] = LimitResetCenter.shared.dashboardPasses(w.id, now: now)
        }
        link?.send(.state(ViewState(preferences: ViewPreferences(), login: LaunchAtLoginStore.shared.isEnabled,
            feed: feed.enabled, latest: feed.latest, checked: feed.checked, failed: feed.failed,
            denied: feed.denied, offers: passes)))
    }

    func startView() {
        // A launch by Finder has no owner and must never start another poller.
        var kind: Int32 = 0
        var length = socklen_t(MemoryLayout.size(ofValue: kind))
        guard getsockopt(STDIN_FILENO, SOL_SOCKET, SO_TYPE, &kind, &length) == 0, kind == SOCK_STREAM else {
            NSApp.terminate(nil)
            return
        }
        UserDefaults.standard.addSuite(named: "dev.dashisland.DashIsland")
        let connection = ViewLink(STDIN_FILENO)
        link = connection
        connection.listen { message in
            guard let message else { NSApp.terminate(nil); return }
            self.receiveInView(message)
        }
        DashboardStore.shared.$book.dropFirst().sink { [weak connection] _ in connection?.send(.groupsSaved) }
            .store(in: &subscriptions)
        connection.send(.ready)
    }

    private func receiveInView(_ message: ViewMessage) {
        switch message {
        case .show(let destination):
            shown = true
            UsageOverviewWindow.shared.present(destination)
            link?.send(.shown)
        case .state(let s):
            if !shown { s.preferences.apply() }
            LaunchAtLoginStore.shared.mirror(s.login)
            GlobalResetFeed.shared.mirror(s.feed, latest: s.latest, checked: s.checked, failed: s.failed, denied: s.denied)
            offers = s.offers
        case .focus(let id):
            DashboardStore.shared.reload()
            if DashboardStore.shared.focus != id { DashboardStore.shared.focus = id }
        case let .refreshed(id, changed, fresh):
            pending.removeValue(forKey: id)?.resume(returning: (changed, fresh))
        default: break
        }
    }

    func closeView() {
        guard Self.isView, let link else { return }
        link.send(.closing)
        link.writer.async { DispatchQueue.main.async { NSApp.terminate(nil) } }
    }

    func select(_ id: UUID?) {
        if Self.isView { link?.send(.focus(id)) }
    }

    func update(_ prefs: ViewPreferences) { if Self.isView { link?.send(.preferences(prefs)) } }
    func login(_ value: Bool) { link?.send(.login(value)) }
    func refreshAll() { link?.send(.refreshAll) }
    func quit() { link?.send(.quit) }

    func toggleFeed(_ value: Bool) { link?.send(.toggleFeed(value)) }

    func sync() { if Self.isView { link?.send(.sync) } }

    func refresh(_ scope: Set<String>, manual: Bool) async -> (Bool, Int) {
        guard Self.isView, let link else { return await Self.refreshHere(scope, manual: manual) }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            link.send(.refresh(id, scope, manual))
            Task {
                try? await Task.sleep(for: .seconds(60))
                pending.removeValue(forKey: id)?.resume(returning: (false, 0))
            }
        }
    }

    private static func refreshHere(_ scope: Set<String>, manual: Bool) async -> (Bool, Int) {
        #if ISLAND_COMPARE
        let changed = manual // no vendor requests in an isolated run
        #else
        let changed = await UsageOrchestrator.shared.refreshDashboard(scope: scope, manual: manual)
        #endif
        let report = StatusExport.make(widgets: UsageOrchestrator.shared.widgets, now: Date())
        return (changed, report.accounts.filter { scope.contains($0.dashboardID) && $0.current(at: Date(), generated: report.generatedAt) }.count)
    }
}
#endif
