import AppKit
import SwiftUI

extension EnvironmentValues {
    private enum DashboardVisibleKey: EnvironmentKey { static let defaultValue = true }
    var dashboardVisible: Bool {
        get { self[DashboardVisibleKey.self] }
        set { self[DashboardVisibleKey.self] = newValue }
    }
}

/// The standalone app can display the last report without an island. When the
/// collector is running, open its dashboard and exit instead of hosting a second UI.
@MainActor
enum DashboardLauncher {
    static func openRunningIsland() async -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "dev.dashisland.DashIsland")
            .first(where: { !$0.isTerminated && $0.isFinishedLaunching }),
              let url = app.bundleURL else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        do {
            let opened = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return opened.processIdentifier == app.processIdentifier
        } catch { return false }
    }
}

struct DashboardHeaderButton: ButtonStyle {
    var selected = false
    var radius: CGFloat = 8
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = hovered && enabled
        let alpha = configuration.isPressed ? 0.19 : selected ? 0.13 : highlighted ? 0.07 : 0
        configuration.label
            .foregroundStyle(selected || highlighted ? Color.white : Color.white.opacity(0.82))
            .background(.white.opacity(alpha), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}

/// Keep title-bar dragging local to the unused header space. A window-wide
/// background drag would steal the account rail's move-to-group gesture.
struct DashboardDragArea: NSViewRepresentable {
    final class Region: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {}
}
