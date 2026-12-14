import AppKit
import SwiftUI

/// Dark preferences content hosted in `PrefsWindowController` (not a sheet).
struct PrefsSheet: View {
    @ObservedObject var preferences: PreferencesStore
    @ObservedObject private var launchAtLogin = LaunchAtLoginStore.shared
    @ObservedObject private var targetDisplay = TargetDisplayStore.shared
    var onDone: () -> Void

    /// Leave room for traffic lights under transparent titlebar.
    private let titlebarPad: CGFloat = 36

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header — inset below close button; no competing "Done" chrome.
            HStack {
                Text("Preferences")
                    .font(Typography.settingsTitle)
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
                Button("Usage overview") {
                    onDone()
                    UsageOverviewWindow.shared.present()
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, titlebarPad)
            .padding(.bottom, 12)

            hairline

            // Short screens: the settings scroll; the header and Quit stay put.
            ViewThatFits(in: .vertical) {
                settingsBlocks
                ScrollView(.vertical) { settingsBlocks }
                    .scrollIndicators(.never)
            }

            hairline

            HStack {
                Button("Quit Dash Island") {
                    onDone()
                    NSApp.terminate(nil)
                }
                .font(Typography.settingsRow)
                .foregroundStyle(IslandColor.critical.opacity(0.9))
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .frame(width: 340)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color.black)
        .preferredColorScheme(.dark)
        .onAppear { launchAtLogin.refresh() }
    }

    private var settingsBlocks: some View {
        VStack(alignment: .leading, spacing: 18) {
            prefBlock(title: "DISPLAY MODE") {
                segmented(
                    selection: $preferences.displayMode,
                    options: [
                        (.used, "Used"),
                        (.remaining, "Remaining")
                    ]
                )
            }

            #if !ISLAND_PREVIEW
            prefBlock(title: "COST") {
                segmented(
                    selection: $preferences.displayCurrency,
                    options: [(.usd, "USD"), (.krw, "KRW")]
                )
                Text("API-equivalent estimates. KRW uses a daily rate from open.er-api.com, fetched only while KRW is selected.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.white.opacity(0.40))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .onChange(of: preferences.displayCurrency) { currency in
                if currency == .krw { ExchangeRateStore.shared.refreshIfNeeded() }
            }

            #endif
            AppearanceControls(preferences: preferences)

            prefBlock(title: "AT A GLANCE") {
                prefToggle("Warning color on the rim", isOn: $preferences.glanceRim)
                HStack {
                    Text("Usage beside the notch")
                        .font(Typography.settingsRow)
                        .foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    Picker("Usage beside the notch", selection: $preferences.glanceEarsMode) {
                        Text("Auto").tag(IslandGlance.EarsMode.auto)
                        Text("Always").tag(IslandGlance.EarsMode.always)
                        Text("Never").tag(IslandGlance.EarsMode.never)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 170)
                }
                prefToggle("Usage threshold alerts", isOn: $preferences.alertNotifications)
                prefToggle("Task and reset pass alerts", isOn: $preferences.planningAlerts)
                    .onChange(of: preferences.planningAlerts) { enabled in
                        if enabled { AlertCenter.shared.enablePlanning() }
                    }
                Text("Warn 20 minutes before depletion, when reserves run low, and 24 hours before a pass expires.")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Count available accounts for")
                    .font(Typography.settingsRow)
                    .foregroundStyle(.white.opacity(0.88))
                HStack(spacing: 12) {
                    ForEach(VendorRegistry.all.map { ($0.id, $0.displayName) }, id: \.0) { id, name in
                        Toggle(name, isOn: Binding(
                            get: { preferences.glanceTotalVendors.contains(id) },
                            set: { on in
                                var next = preferences.glanceTotalVendors.filter { $0 != id }
                                if on { next.append(id) }
                                preferences.glanceTotalVendors = next
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                    }
                }
                Text("Choose services to count available accounts. Unknown readings are listed separately.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.white.opacity(0.40))
                    .fixedSize(horizontal: false, vertical: true)
            }

            prefBlock(title: "SCREEN") {
                screenPicker
                Text("Auto: notched if available. Follow cursor: island hops to the display under the mouse. Or pin a specific screen.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.white.opacity(0.40))
                    .fixedSize(horizontal: false, vertical: true)
            }

            prefBlock(title: "UPDATES") {
                Text("Updates depend on activity and service limits. Idle accounts refresh every 15 minutes.")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }

            prefBlock(title: "GENERAL") {
                HStack {
                    Text("Launch at Login")
                        .font(Typography.settingsRow)
                        .foregroundStyle(.white.opacity(0.88))
                    Spacer()
                    Toggle("Launch at Login", isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.setEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .tint(IslandColor.liveTeal)
                }

                Button {
                    UsageOrchestrator.shared.refresh()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Refresh all accounts now")
                            .font(Typography.settingsRow)
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }


    private var screenPicker: some View {
        let displays = DisplayInfo.all()
        return VStack(alignment: .leading, spacing: 6) {
            screenRow(
                title: "Auto",
                subtitle: "Notched if available",
                selected: targetDisplay.choice == .auto
            ) {
                targetDisplay.choice = .auto
            }
            screenRow(
                title: "Follow cursor",
                subtitle: "Hops to the display under the mouse",
                selected: targetDisplay.choice == .followCursor
            ) {
                targetDisplay.choice = .followCursor
            }
            ForEach(displays, id: \.stableID) { info in
                let selected: Bool = {
                    if case .stable(let id) = targetDisplay.choice { return id == info.stableID }
                    return false
                }()
                let badge = [
                    info.isBuiltin ? String(localized: "Built-in") : String(localized: "External"),
                    info.hasNotch ? String(localized: "notch") : nil
                ].compactMap { $0 }.joined(separator: " · ")
                screenRow(
                    title: info.name,
                    subtitle: badge,
                    selected: selected
                ) {
                    targetDisplay.choice = .stable(id: info.stableID)
                }
            }
        }
    }

    private func screenRow(
        title: String,
        subtitle: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? preferences.rimAccent.ink : Color.white.opacity(0.28))
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(title))
                        .font(Typography.settingsRow)
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    Text(LocalizedStringKey(subtitle))
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.white.opacity(0.40))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.10 : 0.04))
            )
        }
        .buttonStyle(.plain)
    }

    private var hairline: some View {
        LinearGradient(
            colors: [.clear, .white.opacity(0.06), .white.opacity(0.06), .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 1)
        .padding(.horizontal, 14)
    }

    private func prefToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(LocalizedStringKey(title))
                .font(Typography.settingsRow)
                .foregroundStyle(.white.opacity(0.88))
            Spacer()
            Toggle(LocalizedStringKey(title), isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .tint(IslandColor.liveTeal)
        }
    }

    private func prefBlock<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(title))
                .font(Typography.settingsSection)
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.45))
            content()
        }
    }

    private func segmented<T: Hashable>(
        selection: Binding<T>,
        options: [(T, String)]
    ) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                let selected = selection.wrappedValue == opt.0
                Button {
                    selection.wrappedValue = opt.0
                } label: {
                    Text(LocalizedStringKey(opt.1))
                        .font(Typography.settingsRow)
                        .foregroundStyle(.white.opacity(selected ? 0.95 : 0.45))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(selected ? 0.12 : 0))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
    }
}

struct AppearanceControls: View {
    @ObservedObject var preferences: PreferencesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("BASE COLOR")
            HStack(spacing: 8) {
                ForEach(PreferencesStore.BaseTone.allCases, id: \.self) { tone in
                    baseButton(tone)
                }
            }
            heading("ACCENT COLOR").padding(.top, 7)
            HStack(spacing: 0) {
                ForEach(PreferencesStore.RimAccent.allCases) { accent in
                    if accent != PreferencesStore.RimAccent.allCases.first { Spacer(minLength: 0) }
                    let chosen = preferences.rimAccent == accent
                    Button { preferences.rimAccent = accent } label: {
                        Circle().fill(accent.color).frame(width: 20, height: 20)
                            .overlay(Circle().strokeBorder(.white.opacity(0.18)))
                            .overlay(Circle().stroke(.white, lineWidth: 1.5).padding(-3).opacity(chosen ? 1 : 0))
                            .frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(accent.label)
                    .accessibilityLabel(accent.label)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(Typography.settingsSection).tracking(0.8).foregroundStyle(.white.opacity(0.55))
    }

    private func baseButton(_ tone: PreferencesStore.BaseTone) -> some View {
        let selected = preferences.baseTone == tone
        let accent = preferences.rimAccent.color
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return Button { preferences.baseTone = tone } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle().trim(from: 0, to: 0.65)
                        .stroke(.white.opacity(0.19), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    Circle().trim(from: 0, to: 0.41)
                        .stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    Capsule().fill(.white).frame(width: 1.5, height: 10).offset(y: -4)
                        .rotationEffect(.degrees(-122))
                    Circle().fill(.white).frame(width: 4, height: 4)
                }
                .frame(width: 27, height: 27).rotationEffect(.degrees(153))
                .frame(height: 20, alignment: .top)
                Text(tone.title).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.74))
            }
            .frame(maxWidth: .infinity, minHeight: 59)
            .background {
                DialSurface(selected: selected, highlighted: false, radius: 11)
                    .environment(\.islandTheme, IslandTheme(base: tone, accent: preferences.rimAccent))
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tone.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
