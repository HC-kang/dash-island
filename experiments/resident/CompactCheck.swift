import SwiftUI

/// Same account snapshot, same pointer notifications and same window geometry.
/// Deliberately never start a provider, network refresh or status publisher.
@main @MainActor
enum CompactCheck {
    static func sample(_ phase: String) {
        var r = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &r) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        precondition(result == 0)
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        let cpu = Double(r.ri_user_time + r.ri_system_time) * Double(scale.numer) / Double(scale.denom) / 1e9
        print("\(phase),\(Double(r.ri_phys_footprint) / 1048576),\(Double(r.ri_lifetime_max_phys_footprint) / 1048576),\(cpu)")
        fflush(stdout)
    }
    static func pointer(_ inside: Bool) {
        NotificationCenter.default.post(name: .dashIslandPointerInsideChanged, object: inside)
    }
    static func sleep(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let bytes = FileHandle.standardInput.readDataToEndOfFile()
        guard let snapshot = try? UsageOverview.read(bytes),
              (try? UsageOrchestrator.shared.restoreForComparison(snapshot)) != nil else { exit(3) }
        let m = IslandModel(notch: NotchInfo.detect(from: DisplayInfo.currentScreen()))
        let w = NSWindow(contentRect: CGRect(origin: .zero, size: m.canvasSize),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.hasShadow = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.alphaValue = 0.015
        w.ignoresMouseEvents = true
        let compact = CommandLine.arguments.contains("--compact")
        if compact { w.contentView = CompactIslandHost(model: m) }
        else { w.contentView = IslandHostingView(rootView: IslandRootView(model: m)) }
        w.contentView?.wantsLayer = true
        w.contentView?.layer?.masksToBounds = false
        let host = w.contentView as? CompactIslandHost
        w.orderFrontRegardless()
        Task {
            await sleep(750)
            precondition(m.expandedItemCount == snapshot.accounts.count)
            let frame = w.frame
            sample("idle")
            pointer(true)
            await sleep(65)
            pointer(false)
            await sleep(300)
            precondition(m.state == .compact && host?.mounted != true)
            precondition(UsageOrchestrator.shared.comparisonRefreshes == 0)
            sample("graze")
            for i in 1...3 {
                let before = DashboardCanvas.draws
                let prior = UsageOrchestrator.shared.comparisonRefreshes
                pointer(true)
                await sleep(850)
                precondition(UsageOrchestrator.shared.comparisonRefreshes == prior + 1, "Missing or duplicate refresh")
                guard m.state == .expanded, DashboardCanvas.draws > before, DashboardCanvas.draws == DashboardCanvas.nativeDraws, w.frame == frame else {
                    fputs("Notch failed to expand and draw\n", stderr)
                    exit(4)
                }
                sample("open-\(i)")
                pointer(false)
                if i == 1 {
                    await sleep(150)
                    pointer(true)
                    await sleep(500)
                    precondition(m.state == .expanded)
                    pointer(false)
                }
                await sleep(1200)
                guard m.state == .compact, host?.mounted != true, w.frame == frame else {
                    fputs("Notch retained interactive view\n", stderr)
                    exit(5)
                }
                if let host { precondition(w.contentView === host) }
                sample("closed-\(i)")
            }
            await sleep(2000)
            sample("settled")
            if let host {
                m.setCompactHidden(true)
                await sleep(80)
                precondition(!host.accessibilityPerformPress())
                m.setCompactHidden(false)
                await sleep(80)
                precondition(host.accessibilityPerformPress())
                await sleep(200)
                precondition(m.state == .expanded)
                await sleep(1200)
                precondition(!host.mounted)
                NotificationCenter.default.post(name: .dashIslandDetailsOpenChanged, object: true)
                await sleep(600)
                precondition(m.state == .expanded)
                NotificationCenter.default.post(name: .dashIslandDetailsOpenChanged, object: false)
                await sleep(1200)
                precondition(m.state == .compact && !host.mounted)
            }
            exit(0)
        }
        NSApp.run()
    }
}
