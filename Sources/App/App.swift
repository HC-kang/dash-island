import AppKit
import SwiftUI
import UserNotifications

#if ISLAND_COMPACT
// Avoid constructing a SwiftUI scene graph for an empty Settings scene.
@main @MainActor
enum DashIslandApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Accessory windows still need responder-chain shortcuts for text fields.
        let menu = NSMenu()
        for (title, items) in [
            ("Dash Island", [("Quit Dash Island", "terminate:", "q")]),
            ("File", [("Close", "performClose:", "w")]),
            ("Edit", [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"),
                      ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                      ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")])
        ] {
            let submenu = NSMenu(title: title)
            for (label, action, key) in items {
                submenu.addItem(withTitle: label, action: NSSelectorFromString(action), keyEquivalent: key)
            }
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
        }
        app.mainMenu = menu
        withExtendedLifetime(delegate) { app.run() }
    }
}
#else
@main
struct DashIslandApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings") { UsageOverviewWindow.open(.settings) }
                        .keyboardShortcut(",", modifiers: .command)
                }
            }
        #if ISLAND_DASHBOARD
        MenuBarExtra("Dash Island Dashboard", systemImage: "gauge.with.dots.needle.50percent") {
            Button("Dash Island / Dashboard") { UsageOverviewWindow.open() }
            Button("Quit Dash Island") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
        #elseif ISLAND_PREVIEW
        MenuBarExtra("Dash Island Preview", systemImage: "gauge.with.dots.needle.50percent") {
            PreviewMenu()
        }
        #endif
    }
}

#endif

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        if info["risk"] as? Bool == true || info["warningTest"] as? Bool == true { return [.banner, .list] }
        return [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.userInfo["globalReset"] as? Bool == true {
            await MainActor.run { UsageOverviewWindow.open() }
            return
        }
        let request = response.notification.request.identifier
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let date = response.notification.date
            await MainActor.run { WarningHistory.shared.mark(request, .opened, delivery: date) }
        }
        guard let id = UUID(uuidString: response.notification.request.content.userInfo["account"] as? String ?? "") else { return }
        let risk = response.notification.request.content.userInfo["risk"] as? Bool == true
        await MainActor.run {
            if risk {
                let account = AlertCenter.shared.destination(for: request, source: id)
                if let row = AccountStore.shared.accounts.first(where: { $0.id == account }) {
                    UsageOverviewWindow.open(account == id ? .account(row.vendorID, account) : .backup(row.vendorID, account))
                } else { UsageOverviewWindow.open() }
                return
            }
            guard AccountStore.shared.accounts.contains(where: { $0.id == id }),
                  let widget = UsageOrchestrator.shared.widgets.first(where: { $0.id == id }) else { return }
            UsageDetailPanel.shared.show(model: widget)
        }
    }

    var island: IslandWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if ISLAND_PREVIEW
        NSApp.setActivationPolicy(.regular)
        #else
        NSApp.setActivationPolicy(.accessory)
        #endif
        #if ISLAND_SPLIT
        if DashboardSessionHost.isView {
            DashboardSessionHost.shared.startView()
            return
        }
        #endif
        let env = ProcessInfo.processInfo.environment
        Log.level = Log.resolveLevel(env: env, defaults: .standard)
        Log.startFile(at: Log.defaultFileURL)
        MainThreadWatchdog.shared.start()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let commit = Bundle.main.object(forInfoDictionaryKey: "DashIslandCommit") as? String ?? "?"
        Log.app.info(
            "launch version=\(version) commit=\(commit) pid=\(ProcessInfo.processInfo.processIdentifier) level=\(Log.level) demo=\(env["DASHISLAND_DEMO"] == "1") support=\(CredentialStore.appSupportURL.path) file=\(Log.fileURL?.path ?? "off")"
        )
        UNUserNotificationCenter.current().delegate = self
        #if ISLAND_DASHBOARD
        Task { @MainActor in
            if !CommandLine.arguments.contains("--orca"), await DashboardLauncher.openRunningIsland() {
                NSApp.terminate(nil)
            } else {
                if !CommandLine.arguments.contains("--orca") { GlobalResetFeed.shared.start() }
                UsageOverviewWindow.open()
            }
        }
        #else
        GlobalResetFeed.shared.start()
        AccountStore.shared.load()
        UsageOrchestrator.shared.startAutoRefresh()
        AlertCenter.shared.start()
        WorkMonitor.shared.start()
        StatusFile.shared.start()
        #if !ISLAND_PREVIEW
        OrcaGuardCenter.shared.start()
        CollectorUpdater.shared.updateIfOutdated()
        #endif
        #if ISLAND_PREVIEW
        // The existing island stays in charge of its accounts and notch.
        UsageOverviewWindow.open()
        #else
        island = IslandWindowController()
        island?.show()
        #endif
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        UsageOverviewWindow.open()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if DashboardNavigation.shared.mayClose() { return .terminateNow }
        UsageOverviewWindow.shared.window?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        #if ISLAND_DASHBOARD
        return CommandLine.arguments.contains("--orca")
        #else
        return false
        #endif
    }
}

#if ISLAND_PREVIEW
/// Keyboard-accessible alternative when the island is hidden by a full-screen app.
private struct PreviewMenu: View {
    @ObservedObject private var usage = UsageOrchestrator.shared
    var body: some View {
        Button("Usage overview") { UsageOverviewWindow.open() }
        Divider()
        ForEach(usage.widgets) { widget in
            Button(widget.title) { UsageDetailPanel.shared.show(model: widget) }
        }
        if usage.widgets.count < AccountStore.maxAccounts {
            Menu("Isolated login") {
                Button("Connect Codex") { AccountChromeActions.beginAdd(adapter: CodexAppServer()) }
            }
        }
        Divider()
        if !usage.widgets.isEmpty { Button("Refresh") { usage.refresh() } }
        Button("Settings") { UsageOverviewWindow.open(.settings) }.keyboardShortcut(",")
        Button("Quit Dash Island") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
#endif
