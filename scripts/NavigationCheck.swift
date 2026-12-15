import AppKit
import SwiftUI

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
        print("PASS: notch dashboard and settings, excluded account detail, one window, six pages, protected draft, detail click, exact account, missing account, close")
    }
}
