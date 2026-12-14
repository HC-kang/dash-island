import SwiftUI

/// Two isolated app bundles with the production socket, views, and account
/// snapshot. No real app delegate, provider API, writes to live data or alerts.
@main @MainActor
enum SessionCheck {
    static let root = CredentialStore.appSupportURL
    static let host = DashboardSessionHost.shared
    static func marker(_ name: String) -> URL { root.appendingPathComponent(name) }

    static func memory() -> Double {
        var usage = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        precondition(status == 0)
        return Double(usage.ri_phys_footprint) / 1048576
    }

    // Include reaped children, not just the cheap parent side of a split open.
    static func cpu() -> Double {
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        var total = 0.0
        for who in [RUSAGE_SELF, RUSAGE_CHILDREN] {
            var r = rusage()
            precondition(getrusage(who, &r) == 0)
            total += seconds(r.ru_utime) + seconds(r.ru_stime)
        }
        return total
    }

    static func wait(_ reason: String, _ check: () -> Bool) async {
        for _ in 0..<300 {
            if check() { return }
            try? await Task.sleep(for: .milliseconds(30))
        }
        fputs("Timed out: \(reason)\n", stderr)
        exit(5)
    }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        guard FileManager.default.fileExists(atPath: marker("isolated").path) else { exit(2) }
        let split = CommandLine.arguments.contains("--split")
        precondition(DashboardCanvas.useNative)
        if DashboardSessionHost.isView {
            host.startView()
            Task { await child() }
        } else {
            Task { await run(split: split) }
        }
        NSApp.run()
    }

    static func child() async {
        let window = UsageOverviewWindow.shared.window!
        await wait("window did not open") { window.isVisible && DashboardCanvas.draws > 0 }
        precondition(DashboardCanvas.nativeDraws > 0)
        let book = DashboardStore.shared.book
        if let group = book.folders.first {
            await wait("initial group") { DashboardStore.shared.focus == group.id }
            host.select(nil)
        }
        let readings = DashboardReadings.load(root: root)!
        let scope = Set(readings.report.accounts.map(\.dashboardID))
        let reply = await host.refresh(scope, manual: true)
        precondition(reply.0 && !scope.isEmpty)
        try? await Task.sleep(for: .milliseconds(900))
        try! String(memory()).write(to: marker("visible"), atomically: true, encoding: .utf8)
        await wait("close") { FileManager.default.fileExists(atPath: marker("close").path) }
        if FileManager.default.fileExists(atPath: marker("crash").path) { exit(9) }
        window.performClose(nil)
    }

    static func run(split: Bool) async {
        guard let source = try? UsageOverview.read(Data(contentsOf: StatusFile.url)),
              (try? UsageOrchestrator.shared.restoreForComparison(source)) != nil else { exit(3) }
        let island = IslandModel(notch: NotchInfo.detect(from: DisplayInfo.currentScreen()))
        let panel = NSWindow(contentRect: CGRect(origin: .zero, size: island.canvasSize),
            styleMask: .borderless, backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.alphaValue = 0.015
        panel.ignoresMouseEvents = true
        panel.contentView = NSHostingView(rootView: IslandRootView(model: island))
        panel.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(500))
        island.setState(.expanded)
        try? await Task.sleep(for: .milliseconds(650))
        precondition(island.expandedItemCount == source.accounts.count && DashboardCanvas.draws > 0)
        island.setState(.compact)
        try? await Task.sleep(for: .seconds(1))
        print("before,0,\(memory()),0")
        for i in 1...3 {
            let startCPU = cpu()
            let store = DashboardStore.shared
            if split {
                store.focus = store.book.folders.first?.id
                for key in ["visible", "close", "crash"] { try? FileManager.default.removeItem(at: marker(key)) }
                if i == 2 { try! Data().write(to: marker("crash")) }
                UsageOverviewWindow.open()
                UsageOverviewWindow.open()
                await wait("child rendering or refresh") { FileManager.default.fileExists(atPath: marker("visible").path) }
                precondition(store.focus == nil && host.connected)
                let child = try! String(contentsOf: marker("visible"), encoding: .utf8)
                print("open,\(i),\(memory()),\(child)")
                try! Data().write(to: marker("close"))
                await wait("view disconnect") { !host.connected }
            } else {
                let before = DashboardCanvas.draws
                UsageOverviewWindow.shared.present()
                await wait("inline rendering") { DashboardCanvas.draws > before }
                try? await Task.sleep(for: .milliseconds(900))
                print("open,\(i),\(memory()),0")
                UsageOverviewWindow.shared.window!.performClose(nil)
            }
            try? await Task.sleep(for: .seconds(1))
            print("closed,\(i),\(memory()),0,\(cpu() - startCPU)")
            fflush(stdout)
        }
        try? await Task.sleep(for: .seconds(2))
        print("settled,3,\(memory()),0")
        if split {
            // Remove only the disposable test executable. Start failure must
            // open the ordinary view in the owner without polling a vendor.
            let file = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/IslandView.app/Contents/MacOS/IslandView")
            precondition(Bundle.main.bundleIdentifier == "dev.dashisland.SessionCheck")
            let hidden = file.appendingPathExtension("unavailable")
            try! FileManager.default.moveItem(at: file, to: hidden)
            defer { try! FileManager.default.moveItem(at: hidden, to: file) }
            UsageOverviewWindow.open()
            precondition(UsageOverviewWindow.shared.window?.isVisible == true && !host.connected)
            UsageOverviewWindow.shared.window?.performClose(nil)
        }
        exit(0)
    }
}
