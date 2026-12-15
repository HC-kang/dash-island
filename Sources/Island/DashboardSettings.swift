import SwiftUI

/// The same dashboard window hosts every page. Preferences are live. Group
/// and pass edits share one draft so changing pages never loses or commits it.
struct DashboardSettings: View {
    @ObservedObject var editor: SettingsSession
    let rows: [StatusExport.Account]
    let headerHeight: CGFloat
    let save: (DashboardBook, DashboardBook) throws -> Void
    @Environment(\.islandTheme) private var theme
    @State private var failure = false

    private var pages: [SettingsPage] {
        if editor.example { return [.accounts, .passes] }
        #if ISLAND_DASHBOARD
        return [.accounts, .passes, .notifications]
        #else
        return SettingsPage.allCases
        #endif
    }
    private var current: SettingsPage { pages.contains(editor.page) ? editor.page : pages[0] }
    private var row: StatusExport.Account? {
        guard let selected = editor.selected else { return rows.first }
        return rows.first { $0.id == selected }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { leave() } label: {
                    Label("Dashboard", systemImage: "chevron.left").fontWeight(.medium)
                        .padding(.horizontal, 9).frame(height: 29).contentShape(Rectangle())
                }.buttonStyle(DashboardHeaderButton()).keyboardShortcut(.cancelAction)
                DashboardDragArea().frame(maxWidth: .infinity, maxHeight: .infinity)
                if editor.dirty {
                    if editor.needsDecision || failure {
                        Text(failure ? "Cannot save. Reopen the editor to check for changes." : "Save or discard your edits first.")
                            .foregroundStyle(IslandColor.warning).font(.callout)
                    }
                    Button("Discard edits") { DashboardNavigation.shared.finish() }
                        .buttonStyle(.plain).foregroundStyle(DeskColor.muted)
                    Button("Save") {
                        do {
                            try save(editor.draft, editor.original)
                            DashboardNavigation.shared.finish()
                        } catch { failure = true }
                    }.buttonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                } else if !editor.example && ![.accounts, .passes].contains(current) {
                    Label("Changes apply immediately", systemImage: "checkmark.circle")
                        .foregroundStyle(DeskColor.muted).font(.callout)
                }
            }.padding(.leading, 92).padding(.trailing, 22).frame(height: headerHeight)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Settings").font(.system(size: 21, weight: .bold))
                        .padding(.leading, 11).padding(.bottom, 14)
                    ForEach(pages, id: \.self) { item in
                        if item == .accounts && item != pages.first { Divider().padding(.vertical, 8) }
                        Button { editor.page = item } label: {
                            HStack(spacing: 10) {
                                Image(systemName: item.icon).frame(width: 19)
                                    .foregroundStyle(current == item ? theme.accent.ink : DeskColor.muted)
                                Text(item.title).fontWeight(current == item ? .semibold : .regular)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 10).frame(height: 35).contentShape(Rectangle())
                        }.buttonStyle(DashboardHeaderButton(selected: current == item))
                            .accessibilityAddTraits(current == item ? .isSelected : [])
                    }
                    Spacer()
                    if editor.example {
                        Label("Example data", systemImage: "flask").foregroundStyle(.orange)
                    } else {
                        #if !ISLAND_PREVIEW
                        Button {
                            guard DashboardNavigation.shared.mayClose() else { return }
                            #if ISLAND_SPLIT
                            if DashboardSessionHost.isView { DashboardSessionHost.shared.quit(); return }
                            #endif
                            NSApp.terminate(nil)
                        } label: {
                            Label("Quit Dash Island", systemImage: "power")
                                .font(.callout).padding(.horizontal, 10).frame(height: 32)
                        }.buttonStyle(DashboardHeaderButton())
                        #endif
                    }
                }.padding(.horizontal, 12).padding(.vertical, 22)
                    .frame(width: 182).background(theme.base.sidebar)
                Divider()
                switch current {
                case .accounts:
                    DashboardEditor(rows: rows, draft: $editor.draft, selected: editor.selected, example: editor.example)
                case .passes:
                    passPage
                default:
                    PrefsSheet(preferences: .shared, page: current).id(current)
                }
            }
        }.background(theme.base.paper)
    }

    private func leave() {
        if editor.dirty { editor.needsDecision = true }
        else { DashboardNavigation.shared.finish() }
    }

    @ViewBuilder private var passPage: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Reset passes").font(.system(size: 22, weight: .semibold))
                    Spacer()
                    Picker("Account", selection: Binding(get: { row?.id ?? "" }, set: { editor.selected = $0 })) {
                        if row == nil { Text("Account").tag("") }
                        ForEach(rows, id: \.id) { account in
                            Text(UsageOverview.name(account.vendor) + " / " + account.label).tag(account.id)
                        }
                    }.labelsHidden().frame(maxWidth: 260)
                }.padding(.horizontal, 24).frame(height: 72)
                if let row {
                    PassWallet(row: row, example: editor.example, passes: Binding(
                        get: { editor.draft.profile(row).passes },
                        set: { editor.draft.profiles[row.dashboardID, default: .init()].passes = $0 }
                    )).id(row.dashboardID).frame(minHeight: 0, maxHeight: .infinity)
                } else {
                    Text("Account unavailable. Refresh the dashboard.")
                        .foregroundStyle(DeskColor.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            Text("No accounts yet").foregroundStyle(DeskColor.muted).frame(maxWidth: .infinity)
        }
    }
}
