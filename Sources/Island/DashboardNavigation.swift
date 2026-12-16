import SwiftUI

enum DashboardDestination: Equatable, Codable, Sendable {
    case overview
    case allocation
    case orca
    case account(String, UUID)
    case backup(String, UUID)
    case settings
}

extension ActiveQuotaRisk {
    func route(_ target: UUID?) -> DashboardDestination {
        guard let target, target != id, target == backup?.id else { return .account(vendor, id) }
        return .backup(vendor, target)
    }
}

enum SettingsPage: CaseIterable {
    case general, appearance, notch, notifications, accounts, passes

    var title: LocalizedStringKey {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .notch: return "Notch & display"
        case .notifications: return "Notifications"
        case .accounts: return "Accounts & groups"
        case .passes: return "Reset passes"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .notch: return "display"
        case .notifications: return "bell"
        case .accounts: return "person.2"
        case .passes: return "ticket"
        }
    }
}

@MainActor
final class SettingsSession: ObservableObject {
    @Published var page: SettingsPage
    @Published var draft: DashboardBook
    @Published var selected: String?
    @Published var needsDecision = false
    let original: DashboardBook
    let example: Bool
    var dirty: Bool { draft != original }

    init(page: SettingsPage, book: DashboardBook, selected: String?, example: Bool) {
        self.page = page
        self.draft = book
        self.original = book
        self.selected = selected
        self.example = example
    }
}

/// Window requests can arrive before SwiftUI mounts or while an editor is active.
@MainActor
final class DashboardNavigation: ObservableObject {
    static let shared = DashboardNavigation()
    @Published var settings: SettingsSession?
    @Published private(set) var request: DashboardDestination?
    private var deferred: DashboardDestination?

    func go(_ destination: DashboardDestination) {
        if let settings {
            if destination == .settings { return }
            if settings.dirty {
                deferred = destination
                settings.needsDecision = true
                return
            }
            self.settings = nil
            deferred = nil
        }
        request = destination
    }

    func consume() { request = nil }

    func finish() {
        settings = nil
        request = deferred
        deferred = nil
    }

    func mayClose() -> Bool {
        guard let settings, settings.dirty else { return true }
        settings.needsDecision = true
        return false
    }

    func reset() {
        request = nil
        deferred = nil
        settings = nil
    }
}

extension Notification.Name {
    static let dashIslandPointerInsideChanged = Notification.Name("dashIslandPointerInsideChanged")
    static let dashIslandRequestKey = Notification.Name("dashIslandRequestKey")
    static let dashIslandPointerCollapsed = Notification.Name("dashIslandPointerCollapsed")
}
