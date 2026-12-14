import SwiftUI

/// An isolated renderer. Never start the app, account store or vendor pollers.
@main
@MainActor
enum MemoryCycles {
    static func report(_ cycle: Int, _ phase: String) {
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
    }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let dashboard = CommandLine.arguments[1] == "dashboard"
        let count = Int(CommandLine.arguments[2])!
        let island = IslandModel(notch: .init(width: 180, height: 32, hasNotch: true,
                                               screenMinX: nil, screenMidX: 600))
        // The separate AppKit renderer must see exactly the same synthetic cards.
        if CommandLine.arguments[1] == "fixture" {
            let cards: [[String: Any]] = DemoWidgets.make(count: count).map { widget in
                let rings: [Double] = [widget.primaryFraction, widget.secondaryFraction, widget.tertiaryFraction].compactMap { $0 }
                return ["title": widget.title, "vendor": widget.vendorID, "rings": rings,
                        "percent": widget.centerPercent, "burn": widget.burnRatio,
                        "period": widget.hoverWindows.first?.label ?? "",
                        "second": widget.hoverWindows.dropFirst().first?.label ?? "",
                        "warn": widget.health != .ok]
            }
            let data: [String: Any] = ["width": island.canvasSize.width, "height": island.canvasSize.height,
                                       "cards": cards]
            FileHandle.standardOutput.write(try! JSONSerialization.data(withJSONObject: data, options: .sortedKeys))
            return
        }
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
            if ProcessInfo.processInfo.environment["ISLAND_LAB_IDLE"] == "1" {
                try? await Task.sleep(for: .seconds(33))
            }
            exit(0)
        }
        NSApp.run()
    }
}
