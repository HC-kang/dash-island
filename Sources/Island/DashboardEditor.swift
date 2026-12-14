import SwiftUI

private let mint = Color(red: 0.35, green: 0.88, blue: 0.74)
private let ink = Color(red: 0.056, green: 0.065, blue: 0.076)
private let smoke = Color(white: 0.71)

extension DashboardBook {
    func accent(_ id: UUID?) -> Color {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return smoke }
        let palette = [mint, Color(red: 0.48, green: 0.70, blue: 1), Color.orange, Color.pink, Color.purple]
        return palette[i % palette.count]
    }

    func icon(_ id: UUID?) -> String {
        switch folders.firstIndex(where: { $0.id == id }) {
        case 0: return "person.fill"
        case 1: return "briefcase.fill"
        case nil: return "tray"
        default: return "folder.fill"
        }
    }
}

struct DashboardEditor: View {
    typealias Row = StatusExport.Account
    let rows: [Row]
    let example: Bool
    let save: (DashboardBook, DashboardBook) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var original: DashboardBook
    @State private var draft: DashboardBook
    @State private var picked: Set<String>
    @State private var hover: String?
    @State private var target: UUID?
    @State private var query = ""
    @State private var naming = false
    @State private var rename: UUID?
    @State private var name = ""
    @State private var removing: DashboardBook.Folder?
    @State private var failure = false
    @State private var undo: DashboardBook?
    @State private var moved = ""
    @State private var dragKey = UUID().uuidString
    private func token(_ row: Row) -> String { dragKey + "-" + row.dashboardID.hashValue.description }

    init(rows: [Row], book: DashboardBook, selected: String?, example: Bool,
         save: @escaping (DashboardBook, DashboardBook) throws -> Void) {
        self.rows = rows
        self.save = save
        self.example = example
        _picked = State(initialValue: Set([selected].compactMap { $0 }))
        _original = State(initialValue: book)
        _draft = State(initialValue: book)
    }

    private var visible: [Row] {
        rows.filter { row in
            query.isEmpty || [row.label, UsageOverview.name(row.vendor), draft.tier(row) ?? "", draft.folderName(row)]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
    private var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        !clean.isEmpty && !draft.folders.contains { $0.id != rename && $0.name.caseInsensitiveCompare(clean) == .orderedSame }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Organize accounts").font(.system(size: 22, weight: .semibold))
                if example { Text("Example").font(.caption).foregroundStyle(.orange) }
                Spacer()
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Search accounts", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    }
                }.foregroundStyle(smoke).padding(.horizontal, 12).frame(width: 205, height: 32)
                    .background(.white.opacity(0.06), in: Capsule())
            }.padding(.horizontal, 24).frame(height: 72)
            HStack(alignment: .top, spacing: 22) {
                VStack(spacing: 10) {
                    HStack {
                        let ids = Set(visible.map(\.id))
                        let all = !ids.isEmpty && ids.isSubset(of: picked)
                        Button {
                            if all { picked.subtract(ids) } else { picked.formUnion(ids) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: all ? "checkmark.circle.fill" : "circle")
                                Text(all ? "Deselect all" : "Select all")
                            }
                        }
                        Spacer()
                        Text("Plan tier").frame(width: 92)
                        Text("Group").frame(width: 83)
                    }.padding(.horizontal, 12).frame(height: 26).font(.system(size: 12)).foregroundStyle(smoke)
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(visible, id: \.id) { row in account(row) }
                            if visible.isEmpty { Text("No matching accounts").foregroundStyle(smoke).padding(28) }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Move to").font(.headline)
                        Spacer()
                        Button { edit(nil) } label: {
                            Image(systemName: "plus").frame(width: 26, height: 26)
                                .background(.white.opacity(0.09), in: Circle())
                        }.help("Add group")
                    }.frame(height: 26)
                    ScrollView {
                        VStack(spacing: 9) {
                            ForEach(draft.folders) { folder in destination(folder) }
                            destination(nil)
                        }
                    }
                    Text("Select accounts or drag them here.").font(.caption).foregroundStyle(smoke)
                }.frame(width: 227)
            }.padding(.horizontal, 21).padding(.bottom, 14)
            Divider()
            HStack(spacing: 14) {
                if failure {
                    Text("Cannot save. Reopen the editor to check for changes.").foregroundStyle(.orange)
                } else {
                    Text(picked.isEmpty && !moved.isEmpty ? moved : String(localized: "\(picked.count) selected"))
                        .foregroundStyle(picked.isEmpty ? smoke : mint)
                    if let undo {
                        Button {
                            draft = undo
                            self.undo = nil
                            moved = ""
                        } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.foregroundStyle(smoke)
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).foregroundStyle(smoke)
                Button {
                    do { try save(draft, original); dismiss() } catch { failure = true }
                } label: {
                    Text("Done").fontWeight(.semibold).foregroundStyle(ink).frame(width: 82, height: 32)
                        .background(mint, in: Capsule())
                }.keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 24).frame(height: 64)
        }.frame(width: 780, height: 528).background(ink).foregroundStyle(.white)
            .buttonStyle(.plain).preferredColorScheme(.dark)
            .onChange(of: visible.map(\.dashboardID)) { _ in
                picked.formIntersection(visible.map(\.id))
            }
            .alert(rename == nil ? "New group" : "Rename group", isPresented: $naming) {
                TextField("Group name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Done") {
                    guard valid else { return }
                    undo = draft
                    if let rename, let i = draft.folders.firstIndex(where: { $0.id == rename }) {
                        draft.folders[i].name = clean
                    } else {
                        let folder = DashboardBook.Folder(name: clean)
                        draft.folders.append(folder)
                        move(picked, to: folder, keepUndo: true)
                    }
                }.disabled(!valid)
            } message: { if rename == nil && !picked.isEmpty { Text("Selected accounts will move to the new group.") } }
            .alert("Remove this group?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                   presenting: removing) { folder in
                Button("Remove group", role: .destructive) { undo = draft; draft.remove(folder.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Accounts and reset passes stay. Group weights are removed.") }
    }

    private func edit(_ folder: DashboardBook.Folder?) {
        name = folder?.name ?? ""
        rename = folder?.id
        naming = true
    }

    private func move(_ ids: Set<String>, to folder: DashboardBook.Folder?, keepUndo: Bool = false) {
        let ids = ids.intersection(visible.map(\.id))
        guard !ids.isEmpty else { return }
        if !keepUndo { undo = draft }
        withAnimation(.easeOut(duration: 0.16)) {
            for row in rows where ids.contains(row.id) {
                draft.profiles[row.dashboardID, default: .init()].folder = folder?.id
            }
            picked = []
            moved = String(localized: "\(ids.count) moved to \(folder?.name ?? String(localized: "Unassigned"))")
        }
    }

    private func account(_ row: Row) -> some View {
        let chosen = picked.contains(row.id)
        let id = draft.profile(row).folder
        let tint = VendorLogoView.markTint(for: row.vendor)
        return HStack(spacing: 6) {
            Button {
                if chosen { picked.remove(row.id) } else { picked.insert(row.id) }
                moved = ""
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16)).foregroundStyle(chosen ? mint : .white.opacity(0.28))
                    VendorLogoView(vendorID: row.vendor, size: 19).frame(width: 34, height: 34)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Text(UsageOverview.name(row.vendor)).font(.system(size: 11)).foregroundStyle(smoke)
                    }
                    Spacer(minLength: 2)
                }.frame(height: 61).contentShape(Rectangle())
            }.accessibilityAddTraits(chosen ? .isSelected : [])
            Menu {
                Button("Automatic") { override(row, "") }
                Divider()
                ForEach(tiers(row.vendor), id: \.self) { tier in
                    Button { override(row, tier) } label: {
                        if tier == draft.tier(row) { Label(tier, systemImage: "checkmark") } else { Text(tier) }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(draft.tier(row) ?? String(localized: "Unknown")).lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }.font(.system(size: 12, weight: .medium)).foregroundStyle(tint)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 92)
                .help(row.plan.map { String(localized: "Reported plan: \($0)") } ?? String(localized: "Tier unknown"))
            HStack(spacing: 5) {
                Circle().fill(draft.accent(id)).frame(width: 6, height: 6)
                Text(draft.folderName(row)).lineLimit(1)
            }.font(.system(size: 12)).frame(width: 83)
        }.padding(.horizontal, 12)
            .background(chosen ? mint.opacity(0.09) : .white.opacity(hover == row.id ? 0.085 : 0.035), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(chosen ? mint.opacity(0.57) : .clear))
            .onHover { hover = $0 ? row.id : nil }
            .draggable(token(row)) { Text(row.label).padding(12).background(ink, in: Capsule()) }
    }

    private func override(_ row: Row, _ value: String) {
        undo = draft
        draft.profiles[row.dashboardID, default: .init()].tier = value
    }

    private func destination(_ folder: DashboardBook.Folder?) -> some View {
        let tint = draft.accent(folder?.id)
        let members = rows.filter { draft.profile($0).folder == folder?.id }
        let hot = folder != nil && target == folder?.id
        return HStack(spacing: 3) {
            Button {
                move(picked, to: folder)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: draft.icon(folder?.id)).font(.system(size: 16))
                        .foregroundStyle(tint).frame(width: 36, height: 36)
                        .background(tint.opacity(0.14), in: Circle())
                    VStack(alignment: .leading, spacing: 5) {
                        Text(folder?.name ?? String(localized: "Unassigned")).font(.headline).lineLimit(1)
                        HStack(spacing: 5) {
                            Text(members.count == 1 ? "1 account" : "\(members.count) accounts").font(.caption).foregroundStyle(smoke)
                            ForEach(UsageOverview.services.filter { v in members.contains { $0.vendor == v } }, id: \.self) { v in
                                VendorLogoView(vendorID: v, size: 11)
                            }
                        }
                    }
                    Spacer(minLength: 1)
                }.frame(height: 78).contentShape(Rectangle())
            }.disabled(picked.isEmpty)
            if let folder {
                Menu {
                    Button("Rename group") { edit(folder) }
                    Button("Remove group", role: .destructive) { removing = folder }
                } label: { Image(systemName: "ellipsis").frame(width: 22, height: 28) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }.padding(.horizontal, 12)
            .background(LinearGradient(colors: [tint.opacity(hot ? 0.25 : 0.115), tint.opacity(0.034)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(tint.opacity(hot ? 0.85 : 0.21)))
            .dropDestination(for: String.self) { values, _ in
                guard let row = rows.first(where: { values.contains(token($0)) }) else { return false }
                move(picked.contains(row.id) ? picked : [row.id], to: folder)
                return true
            } isTargeted: { target = $0 ? folder?.id : nil }
    }

    private func tiers(_ vendor: String) -> [String] {
        switch vendor {
        case "claude": return ["Free","Pro","Max","Max 5x","Max 20x","Team","Enterprise"]
        case "codex": return ["Free","Go","Plus","Pro","Pro Max","Pro 5x","Pro 20x","Business","Enterprise","Edu"]
        case "agy": return ["Free","Pro","Ultra"]
        default: return ["Free","SuperGrok","SuperGrok Heavy","Premium","Premium+"]
        }
    }
}
