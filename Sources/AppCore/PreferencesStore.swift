import Combine
import Foundation
import SwiftUI

/// Global user preferences (UserDefaults only).
///
/// Poll cadence is **not** user-configurable — see `UsageOrchestrator.backgroundPollSeconds`.
/// Usage is informational; we prefer last-good snapshots over burning Claude's usage API.
@MainActor
final class PreferencesStore: ObservableObject {
    static let shared = PreferencesStore()

    enum DisplayMode: String, CaseIterable, Equatable, Sendable {
        /// Rings and center show used fraction (0 → 100%).
        case used
        /// Rings and center show remaining fraction (100% → 0).
        case remaining
    }

    /// One accent for the rim, dial selection and recent activity.
    enum RimAccent: String, CaseIterable, Equatable, Sendable, Identifiable {
        case electric
        case cyber
        case plasma
        case toxic
        case laser
        case ultraviolet
        case magma
        case solar

        var id: String { rawValue }

        var label: String {
            switch self {
            case .electric: return "Electric"
            case .cyber: return "Cyber"
            case .plasma: return "Plasma"
            case .toxic: return "Toxic"
            case .laser: return "Laser"
            case .ultraviolet: return "UV"
            case .magma: return "Magma"
            case .solar: return "Solar"
            }
        }

        var color: Color { tint(white: 0) }

        /// Lift small glyphs off the dark surfaces without a separate glow.
        var ink: Color { tint(white: 0.34) }

        private func tint(white: Double) -> Color {
            let values: (Double, Double, Double)
            switch self {
            case .electric: values = (0.15, 0.95, 1.0)      // icy cyan
            case .cyber: values = (0.20, 1.0, 0.55)       // neon mint
            case .plasma: values = (0.72, 0.25, 1.0)      // electric violet
            case .toxic: values = (0.55, 1.0, 0.12)       // acid lime
            case .laser: values = (1.0, 0.12, 0.55)       // hot pink
            case .ultraviolet: values = (0.45, 0.35, 1.0) // deep UV blue
            case .magma: values = (1.0, 0.22, 0.08)       // neon red-orange
            case .solar: values = (1.0, 0.92, 0.15)       // electric yellow
            }
            func lift(_ value: Double) -> Double { value + (1 - value) * white }
            return Color(red: lift(values.0), green: lift(values.1), blue: lift(values.2))
        }
    }

    enum BaseTone: String, CaseIterable, Sendable {
        case black, graphite, midnight
    }

    private enum Keys {
        static let displayMode = "DashIsland.displayMode"
        static let rimAccent = "DashIsland.rimAccent"
        static let baseTone = "DashIsland.baseTone"
        /// Legacy split keys — ignored after single-rim migration.
        static let compactRim = "DashIsland.rimCompact"
        static let expandedRim = "DashIsland.rimExpanded"
        static let pollSeconds = "DashIsland.pollSeconds"
        static let glanceRim = "DashIsland.glanceRim"
        static let glanceEars = "DashIsland.glanceEars"  // legacy Bool, migrated below
        static let glanceEarsMode = "DashIsland.glanceEarsMode"
        static let planningAlerts = "DashIsland.planningAlerts"
        static let alertNotifications = "DashIsland.alertNotifications"
        static let glanceTotalVendors = "DashIsland.glanceTotalVendors"
        static let displayCurrency = "DashIsland.displayCurrency"
        static let comparison = "DashIsland.comparison"
    }

    /// Writes go back to the store they were read from (a test suite stays out of `.standard`).
    private let defaults: UserDefaults

    /// Used vs remaining for ring/center mapping.
    @Published var displayMode: DisplayMode {
        didSet {
            defaults.set(displayMode.rawValue, forKey: Keys.displayMode)
        }
    }

    /// Shared rim color for compact + expanded.
    @Published var rimAccent: RimAccent {
        didSet {
            defaults.set(rimAccent.rawValue, forKey: Keys.rimAccent)
        }
    }

    @Published var baseTone: BaseTone {
        didSet { defaults.set(baseTone.rawValue, forKey: Keys.baseTone) }
    }

    /// Compact rim turns amber/red when an account nears its limit or needs sign-in.
    @Published var glanceRim: Bool {
        didSet { defaults.set(glanceRim, forKey: Keys.glanceRim) }
    }

    /// When the compact ears (worst account / total, reset countdown) draw.
    @Published var glanceEarsMode: IslandGlance.EarsMode {
        didSet { defaults.set(glanceEarsMode.rawValue, forKey: Keys.glanceEarsMode) }
    }

    /// macOS notifications at 80% / 95%, after a reset, and when sign-in is needed.
    @Published var planningAlerts: Bool {
        didSet { defaults.set(planningAlerts, forKey: Keys.planningAlerts) }
    }

    @Published var alertNotifications: Bool {
        didSet { defaults.set(alertNotifications, forKey: Keys.alertNotifications) }
    }

    @Published var comparisonIDs: Set<AccountID> {
        didSet { defaults.set(comparisonIDs.map(\.uuidString), forKey: Keys.comparison) }
    }

    /// Selected vendors for availability counts.
    @Published var glanceTotalVendors: [String] {
        didSet { defaults.set(glanceTotalVendors, forKey: Keys.glanceTotalVendors) }
    }

    /// API-equivalent cost display. KRW converts at a daily rate (see ExchangeRateStore).
    @Published var displayCurrency: CurrencyDisplay.Currency {
        didSet { defaults.set(displayCurrency.rawValue, forKey: Keys.displayCurrency) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        comparisonIDs = Set((defaults.stringArray(forKey: Keys.comparison) ?? []).compactMap(UUID.init(uuidString:)))
        self.glanceRim = defaults.object(forKey: Keys.glanceRim) as? Bool ?? true
        // Someone who turned the old toggle off keeps them off; everyone else gets Auto.
        self.glanceEarsMode = defaults.choice(Keys.glanceEarsMode)
            ?? ((defaults.object(forKey: Keys.glanceEars) as? Bool) == false ? .never : .auto)
        self.planningAlerts = defaults.bool(forKey: Keys.planningAlerts)
        self.alertNotifications = defaults.object(forKey: Keys.alertNotifications) as? Bool ?? false
        self.glanceTotalVendors = defaults.stringArray(forKey: Keys.glanceTotalVendors) ?? []
        self.displayCurrency = defaults.choice(Keys.displayCurrency) ?? .usd
        self.displayMode = defaults.choice(Keys.displayMode) ?? .used

        #if ISLAND_DASHBOARD
        // The standalone dashboard reads the island's colors, never its other settings.
        let colors = defaults === UserDefaults.standard
            ? UserDefaults(suiteName: "dev.dashisland.DashIsland") ?? defaults : defaults
        #else
        let colors = defaults
        #endif
        self.baseTone = colors.choice(Keys.baseTone) ?? .graphite
        self.rimAccent = colors.choice(Keys.rimAccent)
            ?? colors.string(forKey: Keys.compactRim).flatMap(Self.migrateLegacyRim) ?? .electric
    }

    /// Map old silver/teal-style names if someone had prefs from the brief dual-rim build.
    private static func migrateLegacyRim(_ raw: String) -> RimAccent? {
        switch raw {
        case "silver", "ice": return .electric
        case "teal": return .cyber
        case "claude", "rose": return .laser
        case "codex": return .ultraviolet
        case "grok": return .plasma
        case "amber": return .solar
        default: return RimAccent(rawValue: raw)
        }
    }
}

extension UserDefaults {
    /// A saved choice, or nil when it is missing or no longer offered.
    func choice<Value: RawRepresentable>(_ key: String) -> Value? where Value.RawValue == String {
        string(forKey: key).flatMap(Value.init(rawValue:))
    }

    func json<Value: Decodable>(_ key: String) -> Value? {
        data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    func setJSON(_ value: some Encodable, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) { set(data, forKey: key) }
    }
}
