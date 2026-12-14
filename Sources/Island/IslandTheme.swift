import SwiftUI

/// The camera cutout and its surrounding rail always stay black.
/// Only raised surfaces change. Quota, provider and warning colors keep their meaning.
struct IslandTheme: Equatable {
    let base: PreferencesStore.BaseTone
    let accent: PreferencesStore.RimAccent
}

extension PreferencesStore {
    var islandTheme: IslandTheme { IslandTheme(base: baseTone, accent: rimAccent) }
}

extension PreferencesStore.BaseTone {
    var title: LocalizedStringKey {
        switch self {
        case .black: return "Black"
        case .graphite: return "Graphite"
        case .midnight: return "Midnight"
        }
    }

    var dial: Color {
        switch self {
        case .black: return Color(white: 0.016)
        case .graphite: return Color(red: 0.065, green: 0.073, blue: 0.084)
        case .midnight: return Color(red: 0.055, green: 0.103, blue: 0.174)
        }
    }

    var paper: Color {
        switch self {
        case .black: return .black
        case .graphite: return Color(red: 0.067, green: 0.077, blue: 0.097)
        case .midnight: return Color(red: 0.042, green: 0.075, blue: 0.128)
        }
    }

    var sidebar: Color {
        switch self {
        case .black: return Color(white: 0.047)
        case .graphite: return Color(red: 0.095, green: 0.107, blue: 0.13)
        case .midnight: return Color(red: 0.069, green: 0.116, blue: 0.189)
        }
    }
}

private enum IslandThemeKey: EnvironmentKey {
    static let defaultValue = IslandTheme(base: .graphite, accent: .electric)
}

extension EnvironmentValues {
    var islandTheme: IslandTheme {
        get { self[IslandThemeKey.self] }
        set { self[IslandThemeKey.self] = newValue }
    }
}

struct ActivityInk: ViewModifier {
    @Environment(\.islandTheme) private var theme
    func body(content: Content) -> some View {
        content.foregroundStyle(theme.accent.ink)
    }
}
