import AppKit
import SwiftUI

/// A second presentation of the original app's allowlisted export. The
/// preview does not start a second set of vendor pollers for these accounts.
@MainActor
final class UsageOverviewWindow: NSWindowController, NSWindowDelegate {
    static let shared = UsageOverviewWindow()

    static func open(_ destination: DashboardDestination = .overview) {
        if UsageDetailPanel.shared.isOpen { UsageDetailPanel.shared.close() }
        #if ISLAND_SPLIT
        DashboardSessionHost.shared.open(destination)
        #else
        shared.present(destination)
        #endif
    }

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 780),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = String(localized: "Dash Island / Dashboard")
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
        // AppKit positions all three standard buttons on the unified toolbar's
        // centerline. Keep their native hit areas and full-screen behavior.
        if #available(macOS 13.3, *) {
            w.toolbarStyle = .unified
            w.toolbar = NSToolbar(identifier: "DashIsland.Dashboard")
        }
        w.backgroundColor = NSColor(PreferencesStore.shared.baseTone.paper)
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 850, height: 540)
        w.center()
        super.init(window: w)
        w.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func prepareContent() {
        guard let window else { return }
        if !(window.contentViewController is NSHostingController<UsageOverviewView>) {
            let frame = window.frame
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            let center = window.standardWindowButton(.closeButton).map {
                window.frame.height - $0.convert($0.bounds, to: nil).midY
            } ?? 26
            let height = (20...32).contains(center) ? 2 * center : 52
            let controller = NSHostingController(rootView: UsageOverviewView(headerHeight: height))
            controller.sizingOptions = []
            // The entire first row sits within the native toolbar's safe area.
            if #available(macOS 13.3, *) { controller.safeAreaRegions = [] }
            window.contentViewController = controller
            window.setFrame(frame, display: true)
        }
    }

    func present(_ destination: DashboardDestination = .overview) {
        DashboardNavigation.shared.go(destination)
        prepareContent()
        guard let window else { return }
        #if ISLAND_COMPARE
        window.alphaValue = 0.015
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        #else
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        #endif
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { DashboardNavigation.shared.mayClose() }

    func windowWillClose(_ notification: Notification) {
        DashboardNavigation.shared.reset()
        window?.contentViewController = nil
        #if ISLAND_SPLIT
        DashboardSessionHost.shared.closeView()
        #endif
    }
}

enum DeskColor {
    static let tile = Color.white.opacity(0.052)
    static let muted = Color(red: 0.69, green: 0.73, blue: 0.79)
    static let rule = Color.white.opacity(0.095)
}

struct UsageOverviewView: View {
    private let headerHeight: CGFloat
    typealias Row = StatusExport.Account
    @ObservedObject private var store = DashboardStore.shared
    @ObservedObject private var preferences = PreferencesStore.shared
    @State private var demoBook: DashboardBook
    @State private var demoData: StatusExport
    @State private var demoFocus: UUID?
    @ObservedObject private var navigation = DashboardNavigation.shared
    private let fixture: StatusExport?
    @State private var data: StatusExport?
    @State private var now = Date()
    @State private var service = ""
    @State private var selected: String?
    @State private var initialSelectionMade = false
    @State private var scope: (vendor: String, label: String)?
    private var choice: String { scope?.vendor == active?.vendor ? scope?.label ?? "" : "" }
    @State private var example = false
    @State private var query = ""
    @State private var remainingOverride: Bool?
    @State private var minutes = 90
    @State private var session = DashboardSession()
    private enum Page { case account, activity, allocation }
    @State private var page: Page
    @State private var excluded = Set<String>()
    @State private var preferFable = Set<String>()
    @State private var chartRange: ChartRange = .week
    @State private var activityJump: ActivityJump?
    @State private var matchedAccounts: [String: Account] = [:]
    @State private var history: [String: QuotaHistory] = [:]
    @State private var dragKey = UUID().uuidString
    @State private var target: UUID?
    @State private var saveError = false
    @State private var undoMove: DashboardBook?
    @State private var movedBook: DashboardBook?
    @State private var reload = 0
    @State private var visible = true
    @State private var refreshing = false
    @State private var refreshNote: String?
    @State private var noteVersion = 0
    @State private var failed = false
    @State private var showHelp = false
    @State private var orcaOpen = false

    init(fixture: StatusExport? = nil, fixtureBook: DashboardBook? = nil, initialService: String = "", showGroup: Bool = false, headerHeight: CGFloat = 52) {
        self.headerHeight = headerHeight
        _page = State(initialValue: showGroup ? .activity : .account)
        _service = State(initialValue: initialService)
        self.fixture = fixture
        let sample = fixture ?? UsageOverview.examples(at: Date())
        _demoData = State(initialValue: sample)
        _demoBook = State(initialValue: fixtureBook ?? .demo(sample))
        _data = State(initialValue: fixture)
        _example = State(initialValue: fixture != nil)
        _now = State(initialValue: fixture?.generatedAt ?? Date())
    }

    private var export: StatusExport? { example ? demoData : data }
    private var all: [Row] { export?.accounts ?? [] }
    private var book: DashboardBook { example ? demoBook : store.book }
    private var focus: UUID? { example ? demoFocus : store.focus }
    private var grouped: [Row] { all.filter { focus == nil || book.profile($0).folder == focus } }
    private var rows: [Row] {
        grouped.filter {
            (service.isEmpty || $0.vendor == service) &&
            (query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) ||
             UsageOverview.name($0.vendor).localizedCaseInsensitiveContains(query))
        }
    }
    private var active: Row? {
        let candidates = rows
        if let selected, let row = candidates.first(where: { $0.id == selected }) { return row }
        // A widget can lead the local status file. Never substitute another account.
        if selected != nil && !service.isEmpty && query.isEmpty { return nil }
        return candidates.first
    }

    private func settings(_ page: SettingsPage) {
        navigation.settings = SettingsSession(page: page, book: book, selected: active?.id, example: example)
    }

    private func navigate(_ destination: DashboardDestination) {
        navigation.consume()
        if destination == .overview { return }
        orcaOpen = false
        showHelp = false
        switch destination {
        case .overview: break
        case .allocation:
            if example { switchSource(false) }
            query = ""
            service = ""
            page = .allocation
            reload += 1
        case .orca:
            if example { switchSource(false) }
            orcaOpen = true
        case .settings:
            if example { switchSource(false) }
            settings(.general)
        case let .account(vendor, id), let .backup(vendor, id):
            if case .backup = destination { minutes = 20 }
            switchSource(false)
            page = .account
            let key = vendor + "/" + id.short
            if let focus = store.focus, store.book.profiles[key]?.folder != focus {
                store.focus = nil
                #if ISLAND_SPLIT
                DashboardSessionHost.shared.select(nil)
                #endif
            }
            selected = id.short
            service = vendor
            reload += 1
        }
    }

    private func switchSource(_ demo: Bool) {
        if example != demo {
            excluded.removeAll()
            preferFable.removeAll()
        }
        example = demo
        query = ""; selected = nil; service = ""; scope = nil
        undoMove = nil; dragKey = UUID().uuidString
        demoData.generatedAt = now
        for i in demoData.accounts.indices { demoData.accounts[i].lastSuccessAt = now }
    }

    private var firstRun: Bool {
        #if ISLAND_PREVIEW || ISLAND_SPLIT
        return false
        #else
        return !example && !failed && data?.accounts.isEmpty == true && AccountStore.shared.accounts.isEmpty
        #endif
    }

    private var dashboard: some View {
        // Keep the dial, comparison, action and graph on one quota. An explicit
        // period overrides automatic attention to the first blocking limit.
        let period = page == .account ? active.map {
            $0.trendPeriod(choice: choice, current: current($0), now: now, minutes: minutes,
                           history: history[$0.dashboardID], session: session, example: example)
        } ?? "" : ""
        let plan: DashboardPlan? = {
            guard page == .account, let row = active, let export else { return nil }
            return DashboardPlan(book: book, export: export, anchor: row, label: period, now: now,
                                 minutes: minutes, history: history, session: session, example: example)
        }()
        return VStack(spacing: 0) {
            GeometryReader { proxy in toolbar(compact: proxy.size.width < 970) }.frame(height: headerHeight)
            if !firstRun {
                GeometryReader { proxy in controls(compact: proxy.size.width < 980) }.frame(height: 43)
            }
            if page == .account, !rows.isEmpty {
                DashboardRail(rows: rows, book: book, anchor: active, plan: plan, now: now, current: current, token: token, move: move) { selected = $0; page = .account }
            }
            Rectangle().fill(DeskColor.rule).frame(height: 1)
            HStack(spacing: 0) {
                if page != .account, !rows.isEmpty, let export {
                    GroupUsageView(rows: rows, book: book, focus: focus, filtered: !query.isEmpty, service: service,
                                   now: now, generated: export.generatedAt, example: example, reload: reload,
                                   accounts: matchedAccounts, history: history, session: session,
                                   groupsAvailable: example || !store.readError, refreshing: refreshing, refresh: refreshVisible,
                                   minutes: $minutes, range: $chartRange, jump: $activityJump,
                                   planning: page == .allocation, excluded: $excluded, preferFable: $preferFable) { id, period in
                        scope = rows.first { $0.id == id }.map { ($0.vendor, period) }
                        selected = id
                        page = .account
                    }
                } else if let row = active, let export, let plan {
                    DashboardPlanView(row: row, export: export, plan: plan,
                                      minutes: $minutes, history: history, session: session, example: example,
                                      eligible: store.readError ? [] : Set(matchedAccounts.keys), refreshing: refreshing,
                                      refresh: { refreshLimits([row.dashboardID]) }, select: {
                        scope = (row.vendor, period)
                        query = ""
                        selected = $0
                    }, edit: { settings(.accounts) }, tickets: { settings(.passes) })
                    .id(row.dashboardID)
                    .frame(width: 302).background(preferences.baseTone.sidebar)
                    Rectangle().fill(DeskColor.rule).frame(width: 1)
                    ScrollViewReader { scroll in
                        DashboardScroll(surface: preferences.baseTone.paper) {
                            AccountOverview(row: row, tier: book.tier(row), now: now, current: current(row), example: example,
                                            remaining: Binding(get: { remainingOverride ?? (preferences.displayMode == .remaining) },
                                                               set: { remainingOverride = $0 }),
                                            minutes: $minutes, history: history[row.dashboardID], session: session,
                                            live: session.readings[row.dashboardID] ?? [:],
                                            choice: Binding(get: { period }, set: { scope = (row.vendor, $0) }),
                                            range: $chartRange, account: example ? nil : matchedAccounts[row.dashboardID], jump: $activityJump, reload: reload)
                                .padding(18)
                        }
                        .onChange(of: activityJump?.member) { member in
                            if member == nil { scroll.scrollTo("account-activity", anchor: .top) }
                        }
                    }.id(row.id)
                } else {
                    if firstRun { welcome.frame(maxWidth: .infinity, maxHeight: .infinity) }
                    else { empty.frame(maxWidth: .infinity, maxHeight: .infinity) }
                }
            }
        }
    }

    var body: some View {
        Group {
            if let editor = navigation.settings, fixture == nil {
                DashboardSettings(editor: editor, rows: all, headerHeight: headerHeight) { draft, original in
                    if editor.example { demoBook = draft }
                    else {
                        let activeIDs = Set(all.map(\.dashboardID))
                        for key in draft.profiles.keys where draft.profiles[key] != original.profiles[key] {
                            if draft.profiles[key]?.passes != original.profiles[key]?.passes, !activeIDs.contains(key) {
                                throw CocoaError(.fileNoSuchFile)
                            }
                        }
                        try store.save(draft, replacing: original)
                    }
                }
            } else { dashboard }
        }
        .task(id: navigation.request) {
            guard fixture == nil, let request = navigation.request, !Task.isCancelled else { return }
            navigate(request)
        }
        .frame(minWidth: 850, minHeight: 540)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.islandTheme, preferences.islandTheme)
        .environment(\.dashboardVisible, visible)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            guard fixture == nil, let window = note.object as? NSWindow, window === UsageOverviewWindow.shared.window else { return }
            visible = window.occlusionState.contains(.visible)
        }
        .overlay(alignment: .topTrailing) {
            if let refreshNote {
                Text(refreshNote).font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.trailing, 16).padding(.top, headerHeight - 2).allowsHitTesting(false)
                    .task(id: noteVersion) {
                        do { try await Task.sleep(for: .seconds(4)) } catch { return }
                        self.refreshNote = nil
                    }
            }
        }
        .font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.96))
        .background(preferences.baseTone.paper).environment(\.colorScheme, .dark)
        .onChange(of: preferences.displayMode) { _ in remainingOverride = nil }
        .onChange(of: active?.vendor) { vendor in
            if scope?.vendor != vendor { scope = nil }
        }
        .alert("Cannot save. Reopen the editor to check for changes.", isPresented: $saveError) { Button("OK") {} }
        #if ISLAND_DASHBOARD
        .onAppear {
            if fixture == nil && CommandLine.arguments.contains("--orca") { orcaOpen = true }
        }
        #endif
        .sheet(isPresented: $orcaOpen) {
            OrcaPreflightView(minutes: $minutes, session: session) { selection in
                orcaOpen = false
                guard let selection, !example else { return }
                let row = selection.row
                if let focus, book.profile(row).folder != focus {
                    store.focus = nil
                    #if ISLAND_SPLIT
                    DashboardSessionHost.shared.select(nil)
                    #endif
                }
                query = ""; service = row.vendor; selected = row.id; page = .account
                scope = (row.vendor, selection.period)
                reload += 1
            }
            .environment(\.islandTheme, preferences.islandTheme)
        }
        #if !ISLAND_PREVIEW
        // Never pause the local clock or report reader behind vendor requests.
        // A scope change cancels the next batch, not an in-flight credential refresh.
        .task(id: foregroundScope) {
            let scope = foregroundScope
            guard !scope.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            while !Task.isCancelled {
                if !refreshing, navigation.settings == nil, UsageOverviewWindow.shared.window?.isKeyWindow == true {
                    #if ISLAND_SPLIT
                    _ = await DashboardSessionHost.shared.refresh(scope, manual: false)
                    #else
                    _ = await UsageOrchestrator.shared.refreshDashboard(scope: scope, manual: false)
                    #endif
                }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
        #endif
        .task(id: visible ? reload : -1) {
            guard visible, fixture == nil else { return }
            let root = CredentialStore.appSupportURL.deletingLastPathComponent()
            let directory = root.appendingPathComponent("DashIsland")
            while !Task.isCancelled {
                let readings = await Task.detached(priority: .utility) {
                    DashboardReadings.load(root: directory)
                }.value
                let result = readings?.report
                guard !Task.isCancelled else { return }
                history = readings?.history ?? [:]
                matchedAccounts = readings?.accounts ?? [:]
                if data?.accounts.count != result?.accounts.count {
                    Log.app.info("overview rows=\(result?.accounts.count ?? 0) services=\(Set(result?.accounts.map(\.vendor) ?? []).count)")
                }
                store.reload()
                now = Date()
                if example { demoData.generatedAt = now
                    for i in demoData.accounts.indices { demoData.accounts[i].lastSuccessAt = now }
                }
                failed = result == nil
                #if ISLAND_DASHBOARD
                data = result
                #elseif ISLAND_PREVIEW
                let own = UsageOrchestrator.shared.widgets
                if !own.isEmpty {
                    var combined = result ?? StatusExport(generatedAt: now, accounts: [])
                    combined.accounts += StatusExport.make(widgets: own, now: now).accounts.map {
                        var row = $0
                        row.id = "isolated-" + row.id
                        row.label += " (" + String(localized: "Preview") + ")"
                        return row
                    }
                    data = combined
                } else { data = result }
                #else
                var combined = result
                if var accounts = combined?.accounts {
                    #if ISLAND_SPLIT
                    let session = DashboardSessionHost.shared
                    session.sync()
                    for i in accounts.indices {
                        if let passes = session.offers[accounts[i].dashboardID] { accounts[i].passes = passes }
                    }
                    #endif
                    for widget in UsageOrchestrator.shared.widgets where !widget.identityMismatch {
                        guard let i = accounts.firstIndex(where: { $0.id == widget.id.short && $0.vendor == widget.vendorID }),
                              let passes = LimitResetCenter.shared.dashboardPasses(widget.id, now: now) else { continue }
                        accounts[i].passes = passes
                    }
                    combined?.accounts = accounts
                }
                data = combined
                #endif
                if let data {
                    session.update(data, accounts: matchedAccounts)
                    if !initialSelectionMade && !data.accounts.isEmpty {
                        initialSelectionMade = true
                        if selected == nil, navigation.request == nil, navigation.settings == nil,
                           page == .account, !example, service.isEmpty, query.isEmpty, !orcaOpen {
                            selected = DashboardPlan.initialAccount(in: rows, generated: data.generatedAt, now: now,
                                minutes: minutes, history: history, session: session, matched: Set(matchedAccounts.keys))
                        }
                    }
                } else { session = DashboardSession() }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    private var foregroundScope: Set<String> {
        guard visible, fixture == nil, !example else { return [] }
        return Set(rows.map(\.dashboardID))
    }

    private func current(_ row: Row) -> Bool {
        guard let export else { return false }
        return row.current(at: now, generated: export.generatedAt)
    }

    private func refreshVisible() {
        refreshLimits(Set(rows.map(\.dashboardID)))
    }

    private func refreshLimits(_ scope: Set<String>) {
        guard !example, !refreshing, !scope.isEmpty else { return }
        refreshing = true
        refreshNote = nil
        Task { @MainActor in
            defer { refreshing = false }
            #if ISLAND_DASHBOARD
            if !CommandLine.arguments.contains("--orca"), await DashboardLauncher.openRunningIsland() {
                NSApp.terminate(nil)
                return
            }
            refreshNote = String(localized: "Viewing saved data. Open Dash Island to refresh limits.")
            #elseif ISLAND_PREVIEW
            refreshNote = String(localized: "Reload local readings")
            #else
            #if ISLAND_SPLIT
            let (changed, fresh) = await DashboardSessionHost.shared.refresh(scope, manual: true)
            #else
            let changed = await UsageOrchestrator.shared.refreshDashboard(scope: scope, manual: true)
            let report = StatusExport.make(widgets: UsageOrchestrator.shared.widgets, now: Date())
            let fresh = report.accounts.filter { scope.contains($0.dashboardID) && $0.current(at: Date(), generated: report.generatedAt) }.count
            #endif
            if !example, scope == Set(rows.map(\.dashboardID)) || (scope.count == 1 && scope.first == active?.dashboardID) {
                let status = String(localized: "Current readings") + "  " + String(fresh) + "/" + String(scope.count)
                refreshNote = changed || fresh == scope.count ? status :
                    status + "   " + String(localized: "Waiting for the next allowed request")
            }
            #endif
            noteVersion += 1
            reload += 1
        }
    }

    @ViewBuilder private func toolbar(compact: Bool) -> some View {
        if firstRun {
            HStack {
                Text("Dash Island").font(.headline)
                DashboardDragArea().frame(maxWidth: .infinity, maxHeight: .infinity)
                Button { settings(.general) } label: {
                    Image(systemName: "gearshape").frame(width: 30, height: 30).contentShape(Rectangle())
                }.buttonStyle(DashboardHeaderButton()).help("Settings").accessibilityLabel("Settings")
            }.padding(.leading, 97).padding(.trailing, 12).frame(height: headerHeight)
        } else { dashboardToolbar(compact: compact) }
    }

    private func dashboardToolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : 5) {
            ForEach([""] + UsageOverview.services, id: \.self) { key in
                let count = grouped.filter { key.isEmpty || $0.vendor == key }.count
                Button {
                    service = key
                    query = ""
                    selected = nil
                } label: {
                    HStack(spacing: compact ? 4 : 7) {
                        if !key.isEmpty { VendorLogoView(vendorID: key, size: 15) }
                        Text(key.isEmpty ? String(localized: "All") : UsageOverview.name(key))
                            .fontWeight(.medium)
                        Text("\(count)").monospacedDigit().foregroundStyle(DeskColor.muted)
                    }
                    .padding(.horizontal, compact ? 6 : 10).frame(height: 30)
                    .contentShape(Rectangle())
                }.buttonStyle(DashboardHeaderButton(selected: service == key))
                    .accessibilityAddTraits(service == key ? .isSelected : [])
            }
            DashboardDragArea().frame(minWidth: 12, maxWidth: .infinity, maxHeight: .infinity)
            if example {
                Button { switchSource(false) } label: {
                    Label("Exit example", systemImage: "flask.fill")
                        .foregroundStyle(.orange).padding(.horizontal, 6).frame(height: 30)
                }.buttonStyle(DashboardHeaderButton())
            } else {
                Button { orcaOpen = true } label: {
                    Label("Orca", systemImage: "checklist")
                        .padding(.horizontal, 6).frame(height: 30).contentShape(Rectangle())
                }.buttonStyle(DashboardHeaderButton()).help("Orca preflight").accessibilityLabel("Orca preflight")
            }
            Button { settings(example ? .accounts : .general) } label: {
                Image(systemName: "gearshape").frame(width: 30, height: 30).contentShape(Rectangle())
            }.help("Settings").accessibilityLabel("Settings").buttonStyle(DashboardHeaderButton())
                #if ISLAND_COMPACT
                .keyboardShortcut(",", modifiers: .command)
                #endif
            Button(action: refreshVisible) {
                Group {
                    if refreshing { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }.frame(width: 30, height: 30).contentShape(Rectangle())
            }.help("Refresh limits for visible accounts").accessibilityLabel("Refresh limits for visible accounts")
                .buttonStyle(DashboardHeaderButton()).keyboardShortcut("r").disabled(example || refreshing)
            Menu {
                Button("Organize accounts") { settings(.accounts) }
                if !example { Button("Codex Reset") { settings(.notifications) } }
                Divider()
                if !example { Button("Try example") { switchSource(true) } }
                Button("About the readings") { showHelp = true }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 30, height: 30)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("More").accessibilityLabel("More")
                .popover(isPresented: $showHelp, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("About the readings").font(.headline)
                        Text("Manage Claude, Codex, Grok and Antigravity accounts on the main Dash Island notch.")
                        Text("Refresh checks visible accounts. Each service’s request limits still apply.")
                        Text("The trend uses local usage records. Dashed lines show estimates for the selected limit only.")
                    }.fixedSize(horizontal: false, vertical: true).frame(width: 310).padding(18)
                }
        }.padding(.leading, fixture == nil ? 97 : 15).padding(.trailing, 12).frame(height: headerHeight)
            .background(DashboardDragArea())
    }

    private func token(_ row: Row) -> String {
        dragKey + "-" + row.dashboardID.hashValue.description
    }

    private func move(_ row: Row, to folder: UUID?) {
        let original = book
        var draft = original
        draft.profiles[row.dashboardID, default: .init()].folder = folder
        guard draft != original else { return }
        do {
            if example { demoBook = draft } else { try store.save(draft, replacing: original) }
            undoMove = original
            movedBook = draft
        } catch { saveError = true }
    }

    private func groupButton(_ folder: DashboardBook.Folder?, compact: Bool) -> some View {
        let id = folder?.id
        let chosen = focus == id
        let hot = folder != nil && target == id
        let color = draftColor(id)
        return Button {
            if example { demoFocus = id } else {
                store.focus = id
                #if ISLAND_SPLIT
                DashboardSessionHost.shared.select(id)
                #endif
            }
            query = ""; service = ""; selected = nil
        } label: {
            HStack(spacing: 6) {
                if folder != nil {
                    Image(systemName: book.icon(id)).font(.system(size: 11)).foregroundStyle(color)
                }
                Text(folder?.name ?? String(localized: "All groups")).fontWeight(.medium).lineLimit(1)
            }.foregroundStyle(chosen || hot ? .white : DeskColor.muted)
                .padding(.horizontal, compact ? 7 : 11).frame(height: 29)
                .background(color.opacity(hot ? 0.32 : chosen ? 0.13 : 0.035), in: Capsule())
                .overlay(Capsule().strokeBorder(color.opacity(hot ? 1 : chosen ? 0.26 : 0.07)))
                .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
            .dropDestination(for: String.self) { values, _ in
                guard let id, let row = all.first(where: { values.contains(token($0)) }) else { return false }
                move(row, to: id)
                return true
            } isTargeted: { target = $0 ? id : nil }
    }

    private func draftColor(_ id: UUID?) -> Color { id == nil ? .white : book.accent(id) }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 10 : 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    groupButton(nil, compact: compact)
                    ForEach(book.folders) { folder in groupButton(folder, compact: compact) }
                }
            }.frame(maxWidth: compact ? 274 : 289)
            Picker("Dashboard view", selection: $page) {
                Text("Account").tag(Page.account)
                Text("Group usage").tag(Page.activity)
                Text("Task allocation").tag(Page.allocation)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            if let undoMove, let movedBook, movedBook == book {
                Button {
                    do {
                        if example { demoBook = undoMove } else { try store.save(undoMove, replacing: movedBook) }
                        self.undoMove = nil
                    } catch { saveError = true }
                } label: { Image(systemName: "arrow.uturn.backward") }.help("Undo").buttonStyle(.plain)
            }
            if !example && store.readError {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("Cannot read groups").accessibilityLabel("Cannot read groups")
            }
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                TextField("Search accounts", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 10).frame(width: compact ? 160 : 170, height: 27)
                .background(RoundedRectangle(cornerRadius: 7).fill(DeskColor.tile))
        }.padding(.horizontal, 18).frame(height: 43).background(.black)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.stack").font(.system(size: 32)).foregroundStyle(DeskColor.muted)
            if data == nil && !failed && !example {
                ProgressView()
            } else if selected != nil && !service.isEmpty && query.isEmpty {
                Text("Account unavailable. Refresh the dashboard.").font(.headline)
                Button("Show all accounts") { service = ""; selected = nil }
            } else if focus != nil && grouped.isEmpty && !all.isEmpty {
                Text("No accounts in this group").font(.headline)
                Button("Organize accounts") { settings(.accounts) }
            } else if !query.isEmpty || !service.isEmpty {
                Text("No matching accounts").font(.headline)
                Button("Show all accounts") { query = ""; service = ""; selected = nil }
            } else {
                Text(failed ? "Cannot read Dash Island data" : "No accounts yet").font(.headline)
                Text("Open Dash Island and add an account. This window reads its local usage report.")
                    .foregroundStyle(DeskColor.muted).multilineTextAlignment(.center).frame(maxWidth: 325)
                Button("Try example") { switchSource(true) }.buttonStyle(.borderedProminent)
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Text("Check your limits before you start").font(.system(size: 24, weight: .semibold))
            Text("Choose a service to add your first account.").foregroundStyle(DeskColor.muted)
            HStack(spacing: 12) {
                ForEach(VendorRegistry.all.map(\.id), id: \.self) { id in
                    if let vendor = VendorRegistry.adapter(for: id) {
                        Button { AccountChromeActions.beginAdd(adapter: vendor) } label: {
                            VStack(spacing: 13) {
                                VendorLogoView(vendorID: id, size: 27)
                                Text(UsageOverview.name(id)).fontWeight(.medium)
                            }.frame(width: 126, height: 100)
                                .background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 16))
                                .contentShape(Rectangle())
                        }.buttonStyle(DashboardHeaderButton(radius: 16))
                            .accessibilityLabel(Text(vendor.displayName)).accessibilityHint("Add an account")
                    }
                }
            }.padding(.vertical, 14)
            Button { switchSource(true); page = .account } label: {
                Label("Try example", systemImage: "flask").fontWeight(.medium)
                    .foregroundStyle(preferences.islandTheme.accent.ink)
            }.buttonStyle(.plain)
        }
    }
}

private struct AccountOverview: View {
    let row: StatusExport.Account
    let tier: String?
    let now: Date
    let current: Bool
    let example: Bool
    @Binding var remaining: Bool
    @Binding var minutes: Int
    let history: QuotaHistory?
    let session: DashboardSession
    let live: [String: [QuotaHistory.Sample]]
    @Binding var choice: String
    @Binding var range: ChartRange
    let account: Account?
    @Binding var jump: ActivityJump?
    let reload: Int
    @State private var duplicate: StatusExport.Window?

    private var tint: Color { VendorLogoView.markTint(for: row.vendor) }
    private var selected: StatusExport.Window? {
        let matches = row.windows.filter { $0.label == choice }
        return matches.first { $0.resetAt == duplicate?.resetAt } ?? matches.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 14) {
                VendorLogoView(vendorID: row.vendor, size: 32).frame(width: 54, height: 54)
                    .background(RoundedRectangle(cornerRadius: 15).fill(tint.opacity(0.12)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.label).font(.system(size: 23, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        .help(row.label)
                    HStack(spacing: 8) {
                        Text(UsageOverview.name(row.vendor)).foregroundStyle(tint)
                        Text(tier ?? String(localized: "Tier unknown")).lineLimit(1)
                        if !example, let last = row.lastSuccessAt {
                            Text("Last reading \(UsagePace.clock(last, now: now))")
                        }
                    }.font(.system(size: 12)).foregroundStyle(DeskColor.muted)
                }
                Spacer()
                Picker("Display", selection: $remaining) {
                    Text("Used").tag(false)
                    Text("Remaining").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if row.uniqueLogin == false {
                Label("Duplicate login. Check account settings.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(IslandColor.warning)
            } else if !current {
                Label(row.accessDenied == true ? "Service blocked usage" : row.health == "error" ? "Reading failed. Showing the previous values." : "Previous reading. Check the time before using these values.",
                      systemImage: "clock.badge.exclamationmark")
                    .font(.system(size: 12)).foregroundStyle(IslandColor.warning)
            }
            if let selected {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: min(3, row.windows.count))
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(Array(row.windows.enumerated()), id: \.offset) { _, window in
                        Button { choice = window.label; duplicate = window } label: {
                            limitRow(window, active: window == selected)
                        }.buttonStyle(.plain).accessibilityAddTraits(window == selected ? .isSelected : [])
                    }
                }
                trendCard(for: selected)
            } else {
                Text("Quota unavailable").foregroundStyle(DeskColor.muted)
                if !row.windows.isEmpty {
                    Button("Show reported limits") { choice = "" }
                }
            }
            ActivityCard(account: account, example: example, row: row, range: range, now: now, jump: $jump, reload: reload)
                .id("account-activity")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func trendCard(for window: StatusExport.Window) -> some View {
        let unique = row.windows.filter { $0.label == window.label }.count == 1
        let observed = unique ? live[window.label] ?? [] : []
        let archived = unique ? history?.samples[window.label] ?? [] : []
        let rateSource = session.allowsArchive(row, label: window.label)
            ? (archived + observed).sorted { $0.at < $1.at } : observed
        let latest = example ? now : row.lastSuccessAt
        let fresh = current && unique && window.cached != true && window.blocked != true && (window.resetAt ?? .distantPast) > now
        let measured = DashboardHistory(example ? DashboardHistory.example(window, now: now) : archived,
                                        live: example ? DashboardTrend.example(window, now: now) : observed,
                                        window: window, latest: latest, now: now, range: range)
        let trend = DashboardTrend(samples: example ? DashboardTrend.example(window, now: now) : rateSource,
                                   window: window, at: latest, current: fresh, now: now, vendor: row.vendor)
        let (state, blockers) = row.dashboardState(label: window.label, current: current, now: now)
        let weeklyOnly = row.weeklyOnlyForecast(label: window.label, current: current, now: now)
        return TrendCard(window: window, history: measured, trend: trend, tint: tint,
                         duplicateLogin: row.uniqueLogin == false, remaining: remaining, fresh: fresh && (state == .ready || weeklyOnly), weeklyOnly: weeklyOnly, state: state,
                         blockers: blockers.map { WorkForecast.windowName($0.label) }.joined(separator: ", "),
                         range: $range, minutes: minutes)
    }

    private func limitRow(_ window: StatusExport.Window, active: Bool) -> some View {
        let pct = remaining ? 100 - window.usedPercent : window.usedPercent
        let color = window.usedPercent == 100 ? IslandColor.critical : tint
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(WorkForecast.windowName(window.label)).font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).help(window.label)
                Spacer(minLength: 2)
                Text("\(pct)%").monospacedDigit().font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(color)
            }
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.10)).overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: proxy.size.width * CGFloat(pct) / 100)
                }
            }.frame(height: 4)
            Group {
                if window.cached == true { Text("Previous reading") }
                else if let reset = window.resetAt {
                    Text(reset > now ? "Resets \(dateLabel(reset))" : "Awaiting next reading")
                } else { Text("Reset time unavailable") }
            }.font(.system(size: 11)).foregroundStyle(DeskColor.muted).lineLimit(1).minimumScaleFactor(0.8)
        }.padding(.horizontal, 12).frame(height: 68)
            .background(RoundedRectangle(cornerRadius: 10).fill(active ? tint.opacity(0.085) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(active ? tint.opacity(0.48) : DeskColor.rule))
            .contentShape(Rectangle())
    }

    private func dateLabel(_ date: Date) -> String {
        let time = UsagePace.clock(date, now: date)
        guard !Calendar.current.isDate(date, inSameDayAs: now) else { return time }
        return date.formatted(.dateTime.month(.abbreviated).day().locale(.ui)) + " " + time
    }
}

