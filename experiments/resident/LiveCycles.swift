import SwiftUI

/// Noninteractive process. No app delegate, vendor requests, account repair,
/// status writer or service timers. Never persist screenshots or labels.
@main @MainActor
enum LiveCycles {
    static func report(_ cycle: Int, _ phase: String) {
        var r = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &r) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        precondition(status == 0)
        let name = DashboardCanvas.useNative ? "appkit" : "baseline"
        print("\(name),\(cycle),\(phase),\(Double(r.ri_phys_footprint)/1048576),\(Double(r.ri_lifetime_max_phys_footprint)/1048576)")
        fflush(stdout)
    }

    static func main() {
        guard let count = Int(CommandLine.arguments[1]), (1...9999).contains(count), !DemoWidgets.isForced else { exit(2) }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        UserDefaults.standard.addSuite(named: "dev.dashisland.DashIsland")
        let dashboard = CommandLine.arguments.contains("--dashboard")
        let bytes = FileHandle.standardInput.readDataToEndOfFile()
        guard let source = try? UsageOverview.read(bytes),
              (try? UsageOrchestrator.shared.restoreForComparison(source)) != nil,
              !DashboardStore.shared.readError else {
            fputs("Cannot match the account list, samples and status. No example fallback.\n", stderr)
            exit(3)
        }
        let island = IslandModel(notch: NotchInfo.detect(from: DisplayInfo.currentScreen()))
        let size = dashboard ? CGSize(width: 1060, height: 780) : island.canvasSize
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 15, y: 10), size: size),
                              styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.hasShadow = false
        window.backgroundColor = .clear
        window.alphaValue = 0.015
        window.ignoresMouseEvents = true
        if !dashboard {
            window.contentView = NSHostingView(rootView: IslandRootView(model: island))
            window.orderFrontRegardless()
        }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            report(0, "start")
            for cycle in 1...count {
                let before = DashboardCanvas.draws
                if dashboard {
                    let controller = NSHostingController(rootView: UsageOverviewView(showGroup: cycle.isMultiple(of: 2)))
                    controller.sizingOptions = []
                    window.contentViewController = controller
                    window.orderFrontRegardless()
                } else {
                    island.setState(.expanded)
                }
                try? await Task.sleep(for: .milliseconds(dashboard ? 1500 : 550))
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                if !dashboard && island.expandedItemCount != source.accounts.count { exit(4) }
                if DashboardCanvas.draws == before && source.accounts.contains(where: { !$0.windows.isEmpty }) {
                    fputs("No plots drawn for this view.\n", stderr)
                    exit(5)
                }
                report(cycle, "open")
                if dashboard {
                    window.orderOut(nil)
                    window.contentViewController = nil
                } else {
                    island.setState(.compact)
                }
                try? await Task.sleep(for: .milliseconds(400))
                report(cycle, "closed")
            }
            try? await Task.sleep(for: .seconds(3))
            if DashboardCanvas.useNative && DashboardCanvas.nativeDraws == 0 {
                fputs("No native plots rendered.\n", stderr)
                exit(5)
            }
            report(count, "settled")
            exit(0)
        }
        NSApp.run()
    }
}
