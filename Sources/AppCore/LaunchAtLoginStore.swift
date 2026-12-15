import Combine
import Foundation
import ServiceManagement

/// macOS 13+ login item via `SMAppService.mainApp`.
@MainActor
final class LaunchAtLoginStore: ObservableObject {
    static let shared = LaunchAtLoginStore()

    @Published private(set) var isEnabled: Bool

    init() {
        self.isEnabled = Self.readEnabled()
    }

    #if ISLAND_SPLIT
    func mirror(_ value: Bool) { if isEnabled != value { isEnabled = value } }
    #endif

    func refresh() {
        #if ISLAND_SPLIT
        if DashboardSessionHost.isView { return }
        #endif
        isEnabled = Self.readEnabled()
    }

    func setEnabled(_ enabled: Bool) {
        #if ISLAND_SPLIT
        if DashboardSessionHost.isView { DashboardSessionHost.shared.login(enabled); return }
        #endif
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            isEnabled = Self.readEnabled()
        } catch {
            Log.app.warn("launchAtLogin failed enabled=\(enabled) error=\(error.localizedDescription)")
            isEnabled = Self.readEnabled()
        }
    }

    private static func readEnabled() -> Bool {
        SMAppService.mainApp.status == .enabled
    }
}
