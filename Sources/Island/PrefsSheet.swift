import AppKit
import SwiftUI

struct PrefsSheet: View {
    @ObservedObject var preferences: PreferencesStore
    @ObservedObject private var launchAtLogin = LaunchAtLoginStore.shared
    @ObservedObject private var targetDisplay = TargetDisplayStore.shared
    let page: SettingsPage
    @State private var displays = DisplayInfo.all()
    @State private var customizeGlance = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                Text(page.title).font(.system(size: 22, weight: .semibold))
                switch page {
                case .general: general
                case .appearance:
                    AppearanceControls(preferences: preferences)
                        .padding(20).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 14))
                case .notch: notch
                case .notifications: notifications
                default: EmptyView()
                }
            }.frame(maxWidth: 526, alignment: .leading)
                .padding(.vertical, 25).padding(.horizontal, 24).frame(maxWidth: .infinity)
        }
        .tint(preferences.rimAccent.color)
        #if ISLAND_SPLIT
        .onChange(of: ViewPreferences()) { DashboardSessionHost.shared.update($0) }
        #endif
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 15) {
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
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(DeskColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .onChange(of: preferences.displayCurrency) { currency in
                if currency == .krw { ExchangeRateStore.shared.refreshIfNeeded() }
            }

            #endif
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
                    .tint(preferences.rimAccent.color)
                }

                Button {
                    #if ISLAND_SPLIT
                    if DashboardSessionHost.isView { DashboardSessionHost.shared.refreshAll(); return }
                    #endif
                    UsageOrchestrator.shared.refresh()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Refresh all accounts now")
                            .font(Typography.settingsRow)
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                Text("Updates depend on activity and service limits. Idle accounts refresh every 15 minutes.")
                    .font(.callout).foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.onAppear { launchAtLogin.refresh() }
    }

    private var notch: some View {
        VStack(alignment: .leading, spacing: 15) {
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
                Divider()
                DisclosureGroup(isExpanded: $customizeGlance) {
                    VStack(alignment: .leading, spacing: 9) {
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
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(DeskColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(.top, 8)
                } label: {
                    HStack {
                        Text("Notch summary").font(Typography.settingsRow)
                        Spacer()
                        let vendors = VendorRegistry.all.filter { preferences.glanceTotalVendors.contains($0.id) }
                        if vendors.isEmpty {
                            Text("Closest to limit").foregroundStyle(DeskColor.muted)
                        } else {
                            Text("Available accounts").foregroundStyle(DeskColor.muted)
                            ForEach(vendors.map(\.id), id: \.self) { id in
                                VendorLogoView(vendorID: id, size: 13)
                            }
                        }
                    }
                }
            }

            prefBlock(title: "SCREEN") {
                HStack {
                    Text("Show notch on").font(Typography.settingsRow)
                    Spacer()
                    Picker("Show notch on", selection: Binding(
                        get: { targetDisplay.choice.rawValue },
                        set: { targetDisplay.choice = .init(rawValue: $0) }
                    )) {
                        Text("Auto").tag("auto")
                        Text("Follow cursor").tag("followCursor")
                        if case .stable(let id) = targetDisplay.choice, !displays.contains(where: { $0.stableID == id }) {
                            Text("Disconnected display").tag(id)
                        }
                        ForEach(displays, id: \.stableID) { info in
                            Text(info.name).tag(info.stableID)
                        }
                    }.labelsHidden().frame(maxWidth: 230)
                }
                if case .stable(let id) = targetDisplay.choice, !displays.contains(where: { $0.stableID == id }) {
                    Label("Using another screen until this display reconnects.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(IslandColor.warning)
                } else if targetDisplay.choice == .auto {
                    Text("Notched if available").font(.callout).foregroundStyle(DeskColor.muted)
                }
            }
        }
        .onAppear { displays = DisplayInfo.all() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = DisplayInfo.all()
        }
    }

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 15) {
            #if !ISLAND_DASHBOARD
            prefBlock(title: "Alerts") {
                prefToggle("Usage threshold alerts", isOn: $preferences.alertNotifications)
                prefToggle("Task and reset pass alerts", isOn: $preferences.planningAlerts)
                    .onChange(of: preferences.planningAlerts) { enabled in
                        #if ISLAND_SPLIT
                        if DashboardSessionHost.isView { return }
                        #endif
                        if enabled { AlertCenter.shared.enablePlanning() }
                    }
                Text("Warn up to 45 minutes ahead for active work, again at 20 minutes, on low reserves and 24 hours before a pass expires.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
                #if !ISLAND_SPLIT
                WarningStatusView()
                #endif
            }
            #endif
            ResetFeedSettings().padding(17)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 14))
        }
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
                .tint(preferences.rimAccent.color)
        }
    }

    private func prefBlock<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(LocalizedStringKey(title))
                .font(Typography.settingsSection)
                .tracking(0.8)
                .foregroundStyle(DeskColor.muted)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(17).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 14))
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
