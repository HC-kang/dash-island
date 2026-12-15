import AppKit

@main @MainActor
enum NavigationCheck {
    static func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    }

    static func click(_ window: NSWindow, at point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        settle()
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
        try StatusExport.encode(report).write(to: root.appendingPathComponent("status.json"), options: .withoutOverwriting)

        let nav = DashboardNavigation.shared
        UsageOverviewWindow.open(.allocation)
        settle()
        let board = UsageOverviewWindow.shared
        let window = board.window!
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
        print("PASS: excluded account detail, one window, six pages, protected draft, detail click, exact account, missing account, close")
    }
}
