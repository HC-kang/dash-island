import SwiftUI

/// An isolated renderer. Never start the app, account store or vendor pollers.
@main
@MainActor
enum MemoryCycles {
    @discardableResult
    static func report(_ cycle: Int, _ phase: String) -> Double {
        var usage = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        precondition(status == 0, "Cannot read process footprint")
        let memory = Double(usage.ri_phys_footprint) / 1_048_576
        let peak = Double(usage.ri_lifetime_max_phys_footprint) / 1_048_576
        print("\(CommandLine.arguments[1]),\(cycle),\(phase),\(memory),\(peak)")
        fflush(stdout)
        return peak
    }

    // Isolate the first chart allocation from dashboards that already loaded
    // graphics frameworks. The former 10pt Canvas added ~197 MiB on first use.
    static func timeline(_ window: NSWindow) async {
        let now = Date()
        let end = now.addingTimeInterval(5400)
        let states: [WorkForecast] = [.hold(.waiting), .room(end),
            .risk("wk", now.addingTimeInterval(1400), now.addingTimeInterval(3000)), .full("5h", end)]
        var baseline = 0.0
        for (index, result) in states.enumerated() {
            window.contentView = NSHostingView(rootView:
                WorkTimeline(result: result, now: now, end: end)
                    .padding(15).frame(width: 380, height: 165).background(Color.black))
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(600))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let peak = report(index, ["waiting", "room", "risk", "full"][index])
            if index == 0 { baseline = peak }
            precondition(peak - baseline < 100, "Timeline added at least 100 MiB")
        }
    }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let dashboard = CommandLine.arguments[1] == "dashboard"
        let count = Int(CommandLine.arguments[2])!
        let island = IslandModel(notch: .init(width: 180, height: 32, hasNotch: true,
                                               screenMinX: nil, screenMidX: 600))
        let size = dashboard ? CGSize(width: 1060, height: 780) : island.canvasSize
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 15, y: 10), size: size),
                              styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.hasShadow = false
        window.backgroundColor = .clear
        window.alphaValue = 0.015
        window.ignoresMouseEvents = true
        if CommandLine.arguments[1] == "timeline" {
            window.setContentSize(NSSize(width: 380, height: 165))
            Task {
                await timeline(window)
                exit(0)
            }
            NSApp.run()
            return
        }
        if !dashboard {
            precondition(AccountStore.shared.accounts.isEmpty && DemoWidgets.isForced)
            window.contentView = NSHostingView(rootView: IslandRootView(model: island))
            window.orderBack(nil)
        }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            report(0, "start")
            for cycle in 1...count {
                if dashboard {
                    let view = UsageOverviewView(fixture: UsageOverview.examples(at: Date()),
                                                 showGroup: cycle.isMultiple(of: 2))
                    let controller = NSHostingController(rootView: view)
                    controller.sizingOptions = []
                    window.contentViewController = controller
                    window.orderBack(nil)
                } else {
                    island.setState(.expanded)
                }
                try? await Task.sleep(for: .milliseconds(340))
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                if !dashboard { precondition(island.expandedItemCount == 20) }
                report(cycle, "open")
                if dashboard {
                    window.orderOut(nil)
                    window.contentViewController = nil
                } else {
                    island.setState(.compact)
                }
                try? await Task.sleep(for: .milliseconds(340))
                report(cycle, "closed")
            }
            // Differentiate delayed graphics reclamation from retained state.
            try? await Task.sleep(for: .seconds(3))
            report(count, "settled")
            exit(0)
        }
        NSApp.run()
    }
}
