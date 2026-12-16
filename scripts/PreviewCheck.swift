import AppKit
import SwiftUI

@main
struct PreviewCheck {
    /// Borderless fixtures cannot reveal clipping by a native title bar.
    /// Measure the selected tab in the real hosting controller at both widths.
    @MainActor static func checkDashboardHeader() {
        guard #available(macOS 13.3, *) else { return }
        let dashboard = UsageOverviewWindow.shared
        dashboard.prepareContent()
        let window = dashboard.window!
        defer { window.contentViewController = nil }
        for width: CGFloat in [1060, 850] {
            var frame = window.frame
            frame.size.width = width
            window.setFrame(frame, display: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            let view = window.contentView!
            view.superview?.layoutSubtreeIfNeeded()
            let close = window.standardWindowButton(.closeButton)!
            let center = window.frame.height - close.convert(close.bounds, to: nil).midY
            for x in [115.0, width - 62.0, width - 28.0] {
                let point = NSPoint(x: x, y: window.frame.height - center)
                guard let target = view.superview?.hitTest(point),
                      target === view || target.isDescendant(of: view),
                      !(target is DashboardDragArea.Region) else {
                    preconditionFailure("Title bar intercepted the control at \(point)")
                }
            }
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
            // Inside the leading edge of the selected tab, clear of its label.
            let rows = (0..<Int(50 * scale)).filter { y in
                let color = bitmap.colorAt(x: Int(102 * scale), y: y)?.usingColorSpace(.sRGB)
                return (color?.redComponent ?? 0) > 0.14
            }
            guard let first = rows.first, let last = rows.last else {
                preconditionFailure("Dashboard tab hidden at width \(width)")
            }
            let tab = CGFloat(first + last + 1) / (2 * scale)
            print("Dashboard width \(width), window controls \(center), active tab \(tab)")
            precondition(abs(tab - center) <= 1)
        }
    }

    @discardableResult
    @MainActor static func capture<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat) throws -> NSBitmapImageRep {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosted = NSHostingView(rootView: view.frame(width: width, height: height, alignment: .center)
            .background(Color(white: 0.18)).environment(\.colorScheme, .dark))
        window.contentView = hosted
        window.appearance = NSAppearance(named: .darkAqua)
        hosted.frame = frame
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        hosted.layoutSubtreeIfNeeded()
        let rep = hosted.bitmapImageRepForCachingDisplay(in: frame)!
        hosted.cacheDisplay(in: frame, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name + ".png"))
        return rep
    }

    /// A vertical hand leaves only the red spindle at the center. A raised
    /// spindle would put the dark face or white text on this pixel instead.
    @MainActor static func checkSpindle(size: CGFloat) throws {
        let dial = GaugeRingView(primaryFraction: 0.07, secondaryFraction: nil,
                                 centerPercent: 7, burnRatio: 105.0 / 135.0, tint: .codex, size: size)
        let rep = try capture(dial.background(.black), "spindle-\(Int(size))", width: size, height: size)
        let pixel = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        guard let pixel, pixel.redComponent > 0.6, pixel.redComponent - pixel.greenComponent > 0.25 else {
            preconditionFailure("Missing center spindle at \(size)pt")
        }
    }

    /// Repeatable schedules for old responses after deletion, reauthentication
    /// and out-of-order completion. No scheduler or credentials from a live app.
    private struct Seeded: RandomNumberGenerator {
        var seed: UInt64 = 147
        mutating func next() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed
        }
    }

    @MainActor static func stress(_ now: Date) throws {
        let file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let disk = AccountsPersistence(fileURL: file)
        let store = AccountStore(persistence: disk)
        var rng = Seeded()
        for n in 1...20 {
            let id = UUID()
            try store.add(Account(id: id, vendorID: "codex", label: "Example \(n)",
                                  credentialRef: id.uuidString, sortIndex: n, createdAt: now))
        }
        let ids = store.accounts.map(\.id).shuffled(using: &rng)
        try store.applyOrder(ids)
        let reopened = AccountStore(persistence: disk)
        reopened.load()
        precondition(reopened.accounts.map(\.id) == ids && ids.count == 20)
        let prototype = WidgetViewModel.example(at: now)
        for round in 0..<1000 {
            let slots = ids.shuffled(using: &rng)
            let removed = slots[0], changed = slots[1], failed = slots[2], watched = slots[3]
            var live = Set(ids)
            var gates = PollGenerations()
            var watch = WorkWatch(id: watched, end: now.addingTimeInterval(5400), minutes: 90, model: nil)
            var alarms = 0
            var published: [AccountID: WidgetViewModel] = [:]
            // One in-flight response per account, a second identical reading,
            // and independent transitions which may land first or last.
            for event in (0..<23).shuffled(using: &rng) {
                switch event {
                case 20:
                    live.remove(removed)
                    published[removed] = nil
                    gates.prune(live: live)
                case 21:
                    gates.hold(changed)
                    published[changed] = nil
                    gates.release(changed)
                default:
                    let id = event == 22 ? watched : slots[event]
                    guard gates.accepts(id, generation: 0, live: live) else { continue }
                    var w = prototype
                    w.id = id
                    w.latestFailed = id == failed
                    if id == failed && round % 2 == 0 { w.identityMismatch = true }
                    published[id] = w
                    if watch.update(w, now: now) != nil { alarms += 1 }
                }
            }
            precondition(published.count == 18 && published[removed] == nil && published[changed] == nil)
            precondition(alarms == 1 && published[failed]?.forecast(minutes: 20, now: now).code != "room")
            let export = StatusExport.make(widgets: Array(published.values), now: now)
            let stale = export.accounts.filter(\.stale)
            precondition(stale.count == 1 && stale[0].id == failed.short)
            if round % 2 == 0 { precondition(stale[0].windows.isEmpty) }
        }
        precondition(StatusExport.make(widgets: [], now: now).accounts.isEmpty)
        print("20 accounts restored in order, 1000 synthetic schedules passed")
    }

    @MainActor static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        precondition(VendorRegistry.all.count == 1 && VendorRegistry.all[0] is CodexAppServer)
        precondition(LimitResetCenter.resetter(for: "codex") == nil)
        precondition(CredentialStore.appFolderName == "DashIslandPreview")
        precondition(!PreferencesStore.shared.alertNotifications)
        precondition(UsageOrchestrator.projectableVendors.isEmpty)
        if let binary = ProcessInfo.processInfo.environment["PREVIEW_SMOKE_CLI"], !binary.isEmpty {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: home) }
            do {
                _ = try await CodexAppServer.read(binary: binary, home: home)
                fatalError("Empty home should require login")
            } catch CodexAppServer.Failure.login { print("CLI: isolated login required") }
        }
        let now = Date()
        checkDashboardHeader()
        try stress(now)
        try checkSpindle(size: 80)
        try checkSpindle(size: 96)
        var full = WidgetViewModel.example(at: now, short: 0.08, weekly: 1)
        full.title = "Personal"
        let risk = WidgetViewModel.example(at: now)
        var room = WidgetViewModel.example(at: now, short: 0.15, weekly: 0.18)
        room.title = "Research"
        precondition(risk.forecast(minutes: 90, now: now).code == "risk")
        precondition(room.forecast(minutes: 90, now: now).code == "room")
        room.usageSnapshot?.ordinaryUsageAllowed = nil
        precondition(room.forecast(minutes: 90, now: now).code == "access")
        precondition(room.glanceAccount.unavailable)
        room.usageSnapshot?.ordinaryUsageAllowed = true
        let island = IslandModel(notch: .init(width: 180, height: 32, hasNotch: true, screenMinX: nil, screenMidX: 600))
        island.setState(.expanded)
        var triple = room
        triple.title = "Studio"
        triple.vendorID = "claude"
        triple.tint = .claude
        triple.primaryFraction = 0
        triple.centerPercent = 0
        triple.secondaryFraction = 0.57
        triple.tertiaryFraction = 0.48
        triple.usageSnapshot?.primary = .init(usedFraction: 0, kind: .fiveHour)
        triple.usageSnapshot?.secondary = .init(usedFraction: 0.57, kind: .weekly)
        triple.burnRatio = 0
        var moving = risk
        moving.title = "Lab"
        moving.burnRatio = 1.9
        moving.lastIncreaseAt = now
        var weeklyOnly = WidgetViewModel.example(at: now, short: 0.07)
        weeklyOnly.title = "dev-workspace"
        weeklyOnly.usageSnapshot?.primary = .init(usedFraction: 0.07, resetAt: now.addingTimeInterval(432000), kind: .weekly)
        weeklyOnly.usageSnapshot?.secondary = nil
        weeklyOnly.secondaryFraction = nil
        weeklyOnly.burnRatio = 2
        weeklyOnly.recentCallAt = now
        var quiet = weeklyOnly
        quiet.title = "Personal"
        quiet.recentCallAt = now.addingTimeInterval(-181)
        quiet.burnRatio = 0
        var cooling = triple
        cooling.title = "Design"
        cooling.burnRatio = 1.6
        cooling.lastIncreaseAt = now.addingTimeInterval(-185)
        let claudeJSON = #"{"five_hour":null,"seven_day":{"utilization":10},"limits":[{"kind":"weekly_scoped","percent":1,"scope":{"model":{"display_name":"Fable"}}}]}"#
        let week = ClaudeAdapter.parseUsageResponse(data: Data(claudeJSON.utf8), plan: "Max", fetchedAt: now)
        var maxWidget = triple
        maxWidget.title = "Studio"
        maxWidget.usageSnapshot = week
        maxWidget.primaryFraction = week.primary.usedFraction
        maxWidget.usedPrimaryFraction = week.primary.usedFraction
        maxWidget.centerPercent = IslandGlance.percent(week.primary.usedFraction)
        maxWidget.secondaryFraction = week.secondary?.usedFraction
        maxWidget.tertiaryFraction = week.tertiary?.usedFraction
        maxWidget.hoverWindows = UsageOrchestrator.hoverWindows(snapshot: week, mode: .used)
        precondition(maxWidget.hoverWindows.map(\.label) == ["wk","Fable"] && maxWidget.centerPercent == 10)
        try capture(HStack(spacing: 12) {
            AccountWidget(model: maxWidget)
            AccountWidget(model: triple)
        }.frame(width: 236, height: 144).background(.black)
            .environment(\.islandMotion, .init(reduceMotion: true)), "claude-week", width: 236, height: 144)
        let colorSuite = "ActivityPreview-" + UUID().uuidString
        let colorDefaults = UserDefaults(suiteName: colorSuite)!
        defer { colorDefaults.removePersistentDomain(forName: colorSuite) }
        let prefs = PreferencesStore(defaults: colorDefaults)
        prefs.rimAccent = .magma
        try capture(AppearanceControls(preferences: prefs)
            .frame(width: 304).frame(width: 340, height: 174).background(.black),
            "appearance", width: 340, height: 174)
        let themes = try capture(HStack(spacing: 12) {
            ForEach(PreferencesStore.BaseTone.allCases, id: \.self) { tone in
                VStack(spacing: 8) {
                    AccountWidget(model: weeklyOnly)
                    Text(tone.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }.environment(\.islandTheme, IslandTheme(base: tone, accent: .magma))
            }
        }.frame(width: 348, height: 168).background(.black)
            .environment(\.islandMotion, .init(reduceMotion: true)), "themes", width: 348, height: 168)
        // Sample the actual card clear of the rings, frame and caption.
        let blues = (0..<3).map { i in
            themes.colorAt(x: (19 + 112 * i) * themes.pixelsWide / 348, y: 91 * themes.pixelsHigh / 168)!
                .usingColorSpace(.sRGB)!.blueComponent
        }
        precondition(blues[0] < blues[1] && blues[1] < blues[2])
        let glance = IslandGlance.make(accounts: [quiet, weeklyOnly, triple, moving, cooling].map(\.glanceAccount),
                                      now: now, totalVendors: ["codex", "claude"])
        let band = NotchBandChrome(notchWidth: 180, notchHeight: 32, glance: glance, glanceDot: .orange) {}
        try capture(VStack(spacing: 2) {
            band
            HStack(spacing: 12) {
                AccountWidget(model: quiet)
                AccountWidget(model: weeklyOnly)
                AccountWidget(model: triple)
                AccountWidget(model: moving)
                AccountWidget(model: cooling)
            }
        }.frame(width: 576).padding(.bottom, 12).background(.black)
            .environment(\.islandTheme, prefs.islandTheme)
            .environment(\.islandMotion, .init(reduceMotion: true)), "notch", width: 576, height: 166)
        DashboardStore.shared.focus = DashboardStore.shared.book.folders.last?.id
        var alertBand = band
        alertBand.previewRisk = ActiveQuotaRisk(id: UUID(), vendor: "claude", label: "Studio", window: "wk",
            out: now.addingTimeInterval(480), expires: now.addingTimeInterval(170), reset: now.addingTimeInterval(86400))
        for (name, chrome, width) in [("notch", band, 316), ("notch", band, 576),
                                      ("risk", alertBand, 316), ("risk", alertBand, 576)] {
            let bandImage = try capture(chrome.frame(width: CGFloat(width)).background(.black),
                                        "\(name)-\(width)", width: CGFloat(width), height: 32)
            let scale = bandImage.pixelsWide / width
            for x in ((width - 180) / 2 * scale)..<((width + 180) / 2 * scale) {
                for y in 0..<bandImage.pixelsHigh {
                    let color = bandImage.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    precondition(max(color.redComponent, color.greenComponent, color.blueComponent) < 0.1,
                                 "Notch controls overlap the camera at width \(width), x=\(x)")
                }
            }
        }
        DashboardStore.shared.focus = nil
        let strip = try capture(HStack(spacing: 12) {
            AccountWidget(model: quiet)
            AccountWidget(model: weeklyOnly)
            AccountWidget(model: triple)
            AccountWidget(model: moving)
            AccountWidget(model: cooling)
        }.frame(width: 572, height: 144).background(.black)
            .environment(\.islandTheme, prefs.islandTheme)
            .environment(\.islandMotion, .init(reduceMotion: true)), "activity", width: 572, height: 144)
        // Verify that the marker survives Reduce Motion and expires even
        // when the smoothed needle is still high.
        for i in 0..<5 {
            let x = (62 + 112 * i) * strip.pixelsWide / 572
            let y = 14 * strip.pixelsHigh / 144
            let c = strip.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            if i == 1 || i == 3 { precondition(c.redComponent - c.greenComponent > 0.4) }
            else { precondition(max(c.redComponent, c.greenComponent, c.blueComponent) < 0.4) }
        }
        try capture(HStack(spacing: 12) {
            AccountWidget(model: weeklyOnly)
            AccountWidget(model: triple)
            AccountWidget(model: moving)
            GaugeRingView(primaryFraction: 0.99, secondaryFraction: 0.7, tertiaryFraction: 1,
                          centerPercent: 100, burnRatio: 1, tint: .claude, size: 80, centerLabel: "Fable")
            GaugeRingView(primaryFraction: 1, secondaryFraction: 0.7, tertiaryFraction: 1,
                          centerPercent: 100, burnRatio: 2, tint: .claude, size: 96, centerLabel: "Fable")
        }.frame(width: 568, height: 144).background(.black), "dials", width: 568, height: 144)
        let gauges = GaugeClusterView(widgets: [full, risk, room], accountCount: 3, allowsEditing: false)
        let examples = UsageOverview.examples(at: now)
        try capture(UsageOverviewView(fixture: examples), "overview", width: 1060, height: 800)
        // A valid allowance without recent motion can still have a comparable
        // peak. Make it distinct from a fresh forecast and from a stale quota.
        var held = examples.accounts[0]
        held.windows = [held.windows[1]]
        held.claudeWeeklyOnly = true
        held.passes = nil
        var record = QuotaHistory()
        for i in 0...6 {
            record.samples["wk", default: []].append(.init(at: now.addingTimeInterval(Double(i - 12) * 900),
                used: 0.10 + Double(i) * 0.02, resetAt: held.windows[0].resetAt))
        }
        func comparison(_ row: StatusExport.Account) -> some View {
            let report = StatusExport(generatedAt: now, accounts: [row])
            let plan = DashboardPlan(book: .demo(examples), export: report, anchor: row, label: "wk",
                                     now: now, history: [row.dashboardID: record])
            return DashboardPlanView(row: row, export: report, plan: plan, minutes: .constant(90),
                              history: [row.dashboardID: record], session: .init(), example: false,
                              eligible: [row.dashboardID], refreshing: false, refresh: {}, select: { _ in },
                              edit: {}, tickets: {}).frame(width: 302)
        }
        var staleRow = held
        staleRow.stale = true
        try capture(VStack(alignment: .leading, spacing: 0) {
            Label("Example data", systemImage: "flask").foregroundStyle(.orange).padding(.leading, 18).frame(height: 38)
            HStack(spacing: 1) { comparison(held); comparison(staleRow) }
        }.foregroundStyle(.white).environment(\.colorScheme, .dark).background(Color.black),
        "limited-history", width: 605, height: 248)
        // Same provider, display name and tier in different groups. The lower
        // usage shown on the personal login must not attract a work task.
        var workload = examples
        let labels = ["Studio", "Atlas", "Atlas", "Lab", "Research", "Design", "Edit", "Ops", "Docs", "Nova", "Test", "Draft"]
        workload.accounts = [0,1,1,2,3,4,2,3,4,2,3,4].enumerated().map { i, index in
            var row = examples.accounts[index]
            row.id = "example-\(i)"
            row.label = labels[i]
            if i < 3 {
                row.passes = nil
                row.lastIncreaseAt = nil
                row.windows = [.init(label: "wk", usedPercent: [100, 4, 41][i],
                                     resetAt: now.addingTimeInterval(60000))]
                row.claudeWeeklyOnly = true
            }
            return row
        }
        var groups = DashboardBook.demo(workload)
        let personal = groups.folders[0].id
        groups.profiles[workload.accounts[1].dashboardID]?.folder = personal
        for scene in ["choice", "risk", "unknown"] {
            workload.accounts[2].windows[0].usedPercent = scene == "risk" ? 94 : 41
            workload.accounts[2].stale = scene == "unknown"
            let plan = DashboardPlan(book: groups, export: workload, anchor: workload.accounts[0], label: "wk",
                                     now: now, minutes: 90, example: true)
            let anchor = plan.entries.first { $0.id == workload.accounts[0].id }!
            let backup = plan.alternative(to: anchor, eligible: [], example: true)
            precondition(backup?.id == (scene == "choice" ? workload.accounts[2].id : nil))
            precondition((plan.firstInterruption != nil) == (scene == "risk"))
            try capture(UsageOverviewView(fixture: workload, fixtureBook: groups), "focus-" + scene,
                        width: 850, height: 540)
        }
        var interruption = examples
        interruption.accounts[0].windows[0].usedPercent = 96
        interruption.accounts[1].windows[0].resetAt = now.addingTimeInterval(8000)
        interruption.accounts[1].windows[1].usedPercent = 37
        interruption.accounts[1].lastIncreaseAt = nil
        try capture(UsageOverviewView(fixture: interruption), "interruption", width: 850, height: 540)
        try capture(UsageOverviewView(fixture: examples), "insight", width: 1060, height: 1060)
        try capture(UsageOverviewView(fixture: examples, showGroup: true), "group-usage", width: 1060, height: 1090)
        try capture(UsageOverviewView(fixture: examples, showGroup: true), "group-narrow", width: 850, height: 805)
        let replay = QuotaReplayView(rows: examples.accounts, book: .demo(examples), now: now, generated: now,
                                     example: true, history: [:], minutes: 90, select: { _, _ in })
        try capture(replay.padding(16).frame(width: 512), "replay", width: 512, height: 650)
        let allocation = TaskAllocationView(rows: examples.accounts, book: .demo(examples), now: now,
                                            generated: now, minutes: 20, history: [:], session: .init(),
                                            accounts: [:], excluded: [], example: true, refreshing: false,
                                            refresh: {}, preferFable: .constant([]), select: { _, _ in })
        try capture(allocation.padding(16).frame(width: 512), "allocation", width: 512, height: 760)
        let owner = examples.accounts[0]
        // A picker transition must use new units for both the amount and the winning interval.
        var bursts = [LocalUsageEvent]()
        for i in 0..<7 {
            let timestamp = now.addingTimeInterval(Double(i - 7) * 300 + 1)
            let inputs: Int64 = i == 5 ? 900_000 : 100_000
            let usd: Double = i == 6 ? 9 : 1
            bursts.append(LocalUsageEvent(id: String(i), date: timestamp, model: "Test",
                                          tokens: UsageTokens(input: inputs), reportedDollars: usd))
        }
        let trace = DashboardActivity(events: bursts, catalog: nil, now: now, range: .hour, since: .distantPast)
        let insights = ActivityInsights(GroupActivity(members: [owner.dashboardID: owner.vendor],
            readings: [owner.dashboardID: trace], at: now, range: .hour))
        precondition(insights.spike(money: false)?.observed == 900_000)
        precondition(insights.spike(money: true)?.observed == 9)
        precondition(insights.spike(money: true)?.index == 11 && insights.spike(money: false)?.index == 10)
        let events = [(-420, 1.0), (-100, 3.0), (-45, nil)].enumerated().map { index, pair in
            LocalUsageEvent(id: String(index), date: now.addingTimeInterval(Double(pair.0)),
                            model: index == 2 ? "Unpriced" : "Example Pro",
                            tokens: UsageTokens(input: 500, output: 100, cacheRead: 400), reportedDollars: pair.1)
        }
        let activity = DashboardActivity(events: events, catalog: nil, now: now, range: .hour, since: .distantPast)
        let group = GroupActivity(members: [owner.dashboardID: owner.vendor], readings: [owner.dashboardID: activity],
                                  at: now, range: .hour)
        let drilldown = UsageExplorer(snapshot: ActivityInsights(group), rows: [owner], example: true, money: true, interval: .constant(11), open: { _ in }) { EmptyView() }
        try capture(drilldown.padding(16), "drilldown", width: 510, height: 534)
        var weekly = examples
        weekly.accounts[2].windows.removeFirst()
        weekly.accounts[2].windows[0].usedPercent = 8
        try capture(UsageOverviewView(fixture: weekly, initialService: "codex"), "weekly", width: 900, height: 1000)
        var crowded = examples
        for i in 1...7 {
            var row = examples.accounts[i % 2]
            row.id = "bench-\(i)"
            row.label = "Studio \(i)"
            crowded.accounts.append(row)
        }
        try capture(UsageOverviewView(fixture: crowded), "overflow", width: 1060, height: 630)
        try capture(DashboardEditor(rows: examples.accounts, draft: .constant(.demo(examples)), selected: examples.accounts.first?.id,
                                    example: true).background(Color.black), "groups", width: 780, height: 528)
        for service in UsageOverview.services where service != "claude" {
            try capture(UsageOverviewView(fixture: examples, initialService: service),
                        "overview-" + service, width: 850, height: 620)
        }
        try capture(HStack(spacing: 16) {
            VStack(spacing: 20) {
                IslandRootView(model: island).frame(width: 420, height: 198, alignment: .top).clipped()
                gauges.frame(width: 356, height: 134).background(.black, in: RoundedRectangle(cornerRadius: 22))
                WorkPlannerView(widget: room, peers: [], example: true).frame(width: 350)
            }
            UsageDetailView(initial: risk).frame(width: 400, height: 620)
            UsageDetailView(initial: full).frame(width: 400, height: 620)
        }, "preview", width: 1296, height: 660)
        print("Preview checks passed")
    }
}
