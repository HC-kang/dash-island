import AppKit
import SwiftUI

@main @MainActor
enum NavigationCheck {
    static func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    }

    // Synthetic events stay in this app, but AppKit's pressed-button state
    // is system-wide. A real click or drag blocks group gestures by design.
    static func waitForMouseUp() {
        let deadline = Date().addingTimeInterval(5)
        while NSEvent.pressedMouseButtons != 0 && deadline.timeIntervalSinceNow > 0 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        precondition(NSEvent.pressedMouseButtons == 0, "Physical mouse button is still pressed")
    }

    static func click(_ window: NSWindow, at point: NSPoint) {
        waitForMouseUp()
        // Native switches wait synchronously for mouse-up. SwiftUI buttons
        // return immediately. Keep both events inside the disposable app.
        for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
            else { window.sendEvent(event) }
        }
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            window.sendEvent(up)
        }
        settle()
    }

    static func continuity(_ report: StatusExport, id: UUID) throws {
        let now = report.generatedAt
        var source = report
        var history = [String:QuotaHistory]()
        var links = [String:OrcaPreflight.Link]()
        source.accounts = Array(source.accounts.prefix(3))
        for i in source.accounts.indices {
            var row = source.accounts[i]
            row.uniqueLogin = true
            row.verifiedCallAt = i == 0 ? now : nil
            row.recentCallAt = row.verifiedCallAt
            row.lastIncreaseAt = nil
            row.windows = [.init(label: "wk", usedPercent: [45,32,96][i], resetAt: now.addingTimeInterval(92000))]
            row.claudeWeeklyOnly = row.vendor == "claude"
            row.codexWeeklyOnly = row.vendor == "codex"
            source.accounts[i] = row
            var h = QuotaHistory()
            h.samples["wk"] = [2,1].map { step in
                .init(at: now.addingTimeInterval(-600 * Double(step)),
                      used: Double(row.windows[0].usedPercent - step * (i == 2 ? 4 : 1)) / 100,
                      resetAt: row.windows[0].resetAt)
            }
            history[row.dashboardID] = h
        }
        for vendor in OrcaPreflight.services {
            let ids = source.accounts.filter { $0.vendor == vendor }.map(\.dashboardID)
            links[vendor] = .init(selected: ids[0], available: Set(ids))
        }
        let snapshot = OrcaPreflight(readings: .init(report: source, history: history), links: links,
                                     checked: now, activity: ["claude":.init(working:1)])
        let risk = ActiveQuotaRisk(id: UUID(), vendor: "codex", label: "Personal", window: "wk",
            out: now.addingTimeInterval(600), expires: now.addingTimeInterval(180),
            reset: now.addingTimeInterval(92000),
            backup: .init(id: id, label: report.accounts.last!.label, expires: now.addingTimeInterval(180)))
        precondition(risk.route(id) == .backup("codex", id))
        precondition(risk.route(nil) == .account("codex", risk.id))
        precondition(risk.route(UUID()) == .account("codex", risk.id))
        var selected: (row: StatusExport.Account, period: String)?
        let view = OrcaPreflightView(minutes:.constant(90), session:.init(), close:{ selected = $0 }, fixture:(snapshot,[risk]))
        let hosted = NSHostingView(rootView: view.environment(\.islandTheme, PreferencesStore.shared.islandTheme))
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 548, height: 680),
                             styleMask: .borderless, backing:.buffered, defer:false)
        panel.contentView = hosted
        panel.alphaValue = 0.015
        panel.ignoresMouseEvents = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.orderFrontRegardless()
        settle()
        panel.setContentSize(hosted.fittingSize)
        settle()
        hosted.layoutSubtreeIfNeeded()
        let bitmap = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds)!
        hosted.cacheDisplay(in: hosted.bounds, to: bitmap)
        try bitmap.representation(using:.png,properties:[:])!.write(to: URL(fileURLWithPath:"continuity.png"))
        print("Continuity fixture", hosted.bounds)
        click(panel, at: NSPoint(x: 463, y: panel.frame.height - 345))
        precondition(selected?.row.id == source.accounts[1].id && selected?.period == "wk", "Parallel selection lost its scope")
        click(panel, at: NSPoint(x: 502, y: panel.frame.height - 98))
        click(panel, at: NSPoint(x: 70, y: panel.frame.height - 259))
        precondition(selected?.row.id == source.accounts[0].id && selected?.period == "Fable", "Missing Fable must stay selected")
        print("Verified parallel and Fable scopes")
        click(panel, at: NSPoint(x: 470, y: panel.frame.height - 168))
        UsageOverviewWindow.open(.settings)
        settle()
        precondition(DashboardNavigation.shared.settings?.selected == id.short, "Risk must open exact backup")
        DashboardNavigation.shared.finish()
        UsageOverviewWindow.shared.window?.close()
        print("Verified warning to dashboard backup")
        panel.orderOut(nil)
    }

    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let root = CredentialStore.appSupportURL
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!)
        precondition(root.resolvingSymlinksInPath().path.hasPrefix(home.resolvingSymlinksInPath().path + "/"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var report = UsageOverview.examples(at: Date())
        let id = UUID()
        report.accounts[1].id = id.short
        let row = report.accounts[1]
        precondition(row.vendor == report.accounts[0].vendor)
        var backup = report.accounts[2]
        let backupID = UUID()
        backup.id = backupID.short
        backup.label = "Research Lab"
        backup.windows = [.init(label:"wk", usedPercent:23, resetAt: report.generatedAt.addingTimeInterval(92000))]
        backup.codexWeeklyOnly = true
        report.accounts.append(backup)
        try StatusExport.encode(report).write(to: root.appendingPathComponent("status.json"), options: .withoutOverwriting)

        try continuity(report, id: backupID)
        let nav = DashboardNavigation.shared
        let board = UsageOverviewWindow.shared
        let window = board.window!
        let band = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 576, height: 32),
                            styleMask: .borderless, backing: .buffered, defer: false)
        band.contentView = NSHostingView(rootView: NotchBandChrome(notchWidth: 180, notchHeight: 32) {
            UsageOverviewWindow.open(.settings)
        }.background(.black))
        band.alphaValue = 0.015
        band.ignoresMouseEvents = true
        band.orderFrontRegardless()
        settle()
        click(band, at: NSPoint(x: 49, y: 16))
        precondition(window.isVisible && nav.settings == nil && nav.request == nil, "One click must open the dashboard")
        // Ask AppKit for the secondary menu without showing it over another app.
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 49, y: 16), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: band.windowNumber,
                                       context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
        let groups = DashboardStore.shared
        guard let menu = band.contentView?.menu(for: event) else { fatalError("Missing group menu") }
        do {
            menu.update()
            let names = menu.items.filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title)
            precondition(names == [String(localized: "All groups")] + groups.book.folders.map(\.name),
                         "Unexpected group choices \(names)")
            print("Group choices verified")
        }
        click(band, at: NSPoint(x: 23, y: 16))
        precondition(nav.settings?.page == .general, "The adjacent settings button must remain separate")
        band.orderOut(nil)
        UsageOverviewWindow.open(.allocation)
        settle()
        window.setContentSize(NSSize(width: 850, height: 540))
        settle()
        // Excluding a row only affects suggestions. Its detail must stay clickable.
        click(window, at: NSPoint(x: 29, y: window.frame.height - 228))
        click(window, at: NSPoint(x: 100, y: window.frame.height - 219))
        UsageOverviewWindow.open(.settings)
        settle()
        precondition(nav.settings?.selected == row.id, "Excluded account detail must still open")
        let controller = window.contentViewController!
        let editor = nav.settings!
        precondition(editor.page == .general && !editor.example)
        let frame = window.frame
        for page in SettingsPage.allCases {
            editor.page = page
            settle()
            precondition(window.frame == frame && window.attachedSheet == nil && window.contentViewController === controller)
        }
        editor.draft.folders[0].name = "Edited"
        editor.page = .accounts
        UsageOverviewWindow.open(.settings)
        settle()
        precondition(nav.settings === editor && editor.dirty && !board.windowShouldClose(window))

        let panel = UsageDetailPanel.shared
        let widget = WidgetViewModel(id: id, title: row.label, vendorID: row.vendor, tint: .codex,
            primaryFraction: 0, secondaryFraction: nil, usedPrimaryFraction: 0,
            centerPercent: 0, burnRatio: 0, hoverWindows: [], errorCaption: nil, isAwaitingFirstSample: false)
        panel.show(model: widget)
        let detail = panel.window!
        settle()
        let point = NSPoint(x: detail.frame.width - 110, y: detail.frame.height - 43)
        click(detail, at: point)
        precondition(!panel.isOpen && nav.settings === editor && editor.needsDecision)
        nav.finish()
        precondition(nav.request == .account(row.vendor, id))
        settle()
        precondition(nav.request == nil && nav.settings == nil)
        UsageOverviewWindow.open(.settings)
        settle()
        precondition(nav.settings?.selected == row.id && nav.settings?.dirty == false)
        UsageOverviewWindow.open(.account(row.vendor, UUID()))
        settle()
        UsageOverviewWindow.open(.settings)
        settle()
        precondition(nav.settings != nil && nav.settings?.selected == nil, "Missing account must not select its neighbor")
        precondition(window.contentViewController === controller && board.windowShouldClose(window))
        window.close()
        precondition(nav.settings == nil && window.contentViewController == nil)
        try islandScroll()
        signInWindow()
        print("PASS: notch dashboard and settings, excluded account detail, one window, six pages, protected draft, detail click, exact account, missing account, close")
    }

    /// Cancel stays in reach while the browser with the sign-in page is in front.
    static func signInWindow() {
        let dialogs = IslandDialogController.shared
        var cancelled = 0
        dialogs.showProgress(title: "Sign in again", message: "Sample", vendorID: "codex") { cancelled += 1 }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.level == .islandDialog }),
              let area = NotchInfo.preferredScreen()?.visibleFrame else { fatalError("Missing sign-in window") }
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        settle()
        func browserComesForward() {
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            settle()
        }
        let form = window.frame
        browserComesForward()
        precondition(window.isVisible && !window.hidesOnDeactivate, "Cancel must not leave with the app")
        precondition(window.collectionBehavior.contains(.canJoinAllSpaces), "The browser may be on another Space")
        precondition(!window.frame.intersects(form) && area.contains(window.frame), "The sign-in form must stay clear")
        window.setFrameOrigin(form.origin)
        browserComesForward()
        precondition(window.frame == form, "A window the user moved must stay there")
        click(window, at: NSPoint(x: window.frame.width - 43, y: 33))
        precondition(cancelled == 1 && !dialogs.isProgressOpen && !window.isVisible, "Cancel must end the login once")
        print("PASS: sign-in window stays beside the browser, Cancel ends the login")
    }

    /// Exercise the real island in the disposable home, without posting system events.
    static func islandScroll() throws {
        precondition(!FileManager.default.fileExists(atPath: AccountsPersistence.live.fileURL.path))
        let now = Date()
        let accounts = (0..<10).map { i in
            Account(id: UUID(), vendorID: "codex", label: "Sample \(i)", credentialRef: UUID().uuidString,
                    sortIndex: i, createdAt: now)
        }
        let report = StatusExport(generatedAt: now, accounts: accounts.map {
            .init(id: $0.id.short, label: $0.label, vendor: $0.vendorID, health: "ok", windows: [],
                  lastSuccessAt: nil, stale: false)
        })
        let groups = DashboardStore.shared
        let personal = groups.book.folders[0].id, work = groups.book.folders[1].id
        var book = groups.book
        for (index, row) in report.accounts.enumerated() {
            book.profiles[row.dashboardID] = .init(folder: index < 6 ? personal : work)
        }
        try groups.save(book, replacing: groups.book)
        groups.focus = nil
        try AccountsPersistence.live.save(accounts)
        try UsageOrchestrator.shared.restoreForComparison(report)

        let island = IslandWindowController()
        let window = island.window
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        island.model.setState(.expanded)
        settle()
        func scroll(_ phase: CGScrollPhase?, _ x: Int32, _ y: Int32, outside: Bool = false, shift: Bool = false) {
            waitForMouseUp()
            let raw = CGEvent(scrollWheelEvent2Source: nil, units: phase == nil ? .line : .pixel, wheelCount: 2,
                              wheel1: y, wheel2: x, wheel3: 0)!
            if let phase { raw.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
            let depth = outside ? island.model.blackHeight + 10 : island.model.blackHeight / 2
            raw.location = CGPoint(x: window.frame.width / 2,
                                   y: NSScreen.screens[0].frame.height - window.frame.height + depth)
            raw.flags = shift ? [.maskShift] : []
            let event = NSEvent(cgEvent: raw)!
            window.alphaValue = 0.1
            window.ignoresMouseEvents = false
            window.sendEvent(event)
            window.ignoresMouseEvents = true
            window.alphaValue = 0.01
        }
        func scroller(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(scroller).first
        }
        func expectSlide(_ from: UUID?, _ to: UUID?, _ direction: IslandGroupScroll.Direction) {
            let model = island.model
            precondition(groups.focus == to, "Group gesture was rejected")
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || model.lowPower || model.windowHidden {
                precondition(model.groupSlide == nil)
                return
            }
            guard let slide = model.groupSlide else { fatalError("Group changed without a slide") }
            precondition(slide.from == from && slide.to == to && slide.direction == direction)
        }
        func finishSlide() {
            let deadline = Date().addingTimeInterval(2)
            repeat { settle() } while island.model.groupSlide != nil && deadline.timeIntervalSinceNow > 0
            precondition(island.model.groupSlide == nil, "Outgoing row was not removed")
        }
        precondition(island.model.expandedItemCount == 10)
        let canvas = window.frame
        let heightWithHints = island.model.blackHeight
        precondition(island.model.showsGroupHints)
        precondition(heightWithHints == island.model.notch.height + AccountWidget.cellHeight + 2 * IslandGeometry.groupHintHeight)
        scroll(.began, 0, 120, outside: true)
        scroll(.changed, 0, 100)
        scroll(.ended, 0, 0)
        scroll(.began, 0, -100, shift: true)
        scroll(.ended, 0, 0)
        precondition(groups.focus == nil)
        guard let row = scroller(window.contentView!) else { fatalError("Missing horizontal scroll view") }
        let before = row.contentView.bounds.minX
        scroll(.began, -20, 2)
        scroll(.changed, -65, 5)
        // AppKit applies the accumulated movement on the next display frame.
        settle()
        scroll(.changed, 0, -120)
        scroll(.ended, 0, 0)
        settle()
        precondition(row.contentView.bounds.minX > before && groups.focus == nil, "Horizontal scroll must move accounts only")
        precondition(island.model.groupSlide == nil)
        scroll(.began, 1, 40)
        scroll(.changed, 1, 32)
        expectSlide(nil, personal, .up)
        scroll(.changed, 0, -140)
        scroll(.ended, 0, 0)
        finishSlide()
        precondition(groups.focus == personal && island.model.expandedItemCount == 6)
        precondition(scroller(window.contentView!)?.contentView.bounds.minX == 0, "Show the first account after changing groups")
        scroll(.began, 0, -80)
        scroll(.ended, 0, 0)
        expectSlide(personal, work, .down)
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        scroll(.began, 0, 80)
        scroll(.ended, 0, 0)
        expectSlide(work, personal, .up)
        finishSlide()
        precondition(groups.focus == personal && island.model.expandedItemCount == 6)
        scroll(.began, 0, -80)
        scroll(.ended, 0, 0)
        finishSlide()
        precondition(groups.focus == work && island.model.expandedItemCount == 4)
        precondition(island.model.blackHeight == heightWithHints && window.frame == canvas)
        scroll(nil, 0, 4)
        scroll(nil, 0, 1)
        precondition(groups.focus == work)
        scroll(nil, 0, 1)
        precondition(groups.focus == personal)
        island.model.setState(.compact)
        settle()
        scroll(.began, 0, -72)
        scroll(.ended, 0, 0)
        precondition(groups.focus == work)
        expectSlide(personal, work, .down)
        precondition(island.model.showingGroupName == !island.model.windowHidden)
        island.model.setState(.expanded)
        precondition(island.model.groupSlide == nil && !island.model.showingGroupName)
        island.model.setLowPower(true)
        scroll(.began, 0, 80)
        scroll(.ended, 0, 0)
        precondition(groups.focus == personal && island.model.groupSlide == nil)
        settle()
        precondition(island.model.expandedItemCount == 6)
        precondition(groups.book == book && AccountStore.shared.accounts.map(\.id) == accounts.map(\.id))
        // Removing only the other group's accounts leaves the current row
        // unchanged. The hints and the hover area must still update.
        var single = book
        single.profiles = single.profiles.filter { $0.value.folder == personal }
        try groups.save(single, replacing: book)
        settle()
        precondition(!island.model.showsGroupHints && island.model.expandedItemCount == 6)
        precondition(island.model.blackHeight == island.model.notch.height + IslandGeometry.expandedContentHeight)
        precondition(island.model.hitSize.height == island.model.blackHeight + IslandGeometry.expandedHitPad)
        scroll(.began, 0, -80)
        scroll(.ended, 0, 0)
        precondition(groups.focus == personal)
        try groups.save(book, replacing: single)
        settle()
        precondition(island.model.showsGroupHints && island.model.blackHeight == heightWithHints && window.frame == canvas)
        print("PASS: account scroll, expanded and compact group changes, wheel ticks, bounds and Shift")
        print("PASS: vertical slides, reversal, compact feedback, hover reveal and low power")
        print("PASS: group hints follow account assignments without shifting the window")
    }
}
