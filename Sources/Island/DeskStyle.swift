import SwiftUI

enum DeskColor {
    static let tile = Color.white.opacity(0.052)
    static let muted = Color(red: 0.69, green: 0.73, blue: 0.79)
    static let rule = Color.white.opacity(0.095)
}

/// Share of a capsule track that is filled.
struct MeterBar: View {
    let share: Double
    let fill: Color
    var track: Color = DeskColor.rule
    var height: CGFloat

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(track).overlay(alignment: .leading) {
                Capsule().fill(fill).frame(width: proxy.size.width * share)
            }
        }.frame(height: height).accessibilityHidden(true)
    }
}

/// Hairline that fades out at both ends.
struct FadingRule: View {
    let inset: CGFloat

    var body: some View {
        LinearGradient(colors: [.clear, .white.opacity(0.06), .white.opacity(0.06), .clear],
                       startPoint: .leading, endPoint: .trailing)
            .frame(height: 1)
            .padding(.horizontal, inset)
    }
}

extension View {
    /// Raised tile of the dashboard and its settings.
    func deskCard(_ padding: CGFloat = 16, radius: CGFloat = 16) -> some View {
        self.padding(padding).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: radius))
    }

    /// Small capsule button face.
    func pill(_ fill: Color, height: CGFloat, padding: CGFloat = 9) -> some View {
        self.padding(.horizontal, padding).frame(height: height).background(fill, in: Capsule())
    }

    func mutedCaption() -> some View { font(.caption).foregroundStyle(DeskColor.muted) }
    func warningCaption() -> some View { font(.caption).foregroundStyle(IslandColor.warning) }

    /// Cut a long name in the middle and show all of it on hover.
    func clippedName(_ name: String) -> some View {
        lineLimit(1).truncationMode(.middle).help(name)
    }

    /// The same words for the tooltip and for VoiceOver.
    func named(_ name: LocalizedStringKey) -> some View { help(name).accessibilityLabel(name) }

    /// Plain button that leads to the account it shows.
    func opensAccount() -> some View { buttonStyle(.plain).help("View account in dashboard") }
}

extension Binding where Value == Bool {
    /// True while there is an item. Dismissing clears it.
    init<Item>(isPresent item: Binding<Item?>) {
        self.init(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

/// Task length, the same choices in every planner.
struct DurationPicker: View {
    let title: LocalizedStringKey
    @Binding var minutes: Int

    var body: some View {
        Picker(title, selection: $minutes) {
            ForEach(WorkForecast.durations, id: \.self) { Text("\($0) min").tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
    }
}

/// Tokens or their API price.
struct UnitPicker: View {
    let title: LocalizedStringKey
    @Binding var money: Bool

    var body: some View {
        Picker(title, selection: $money) {
            Text("Tokens").tag(false)
            Text("API estimate").tag(true)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
    }
}

/// Opens ten more rows of a list cut at `shown`; nothing once all `total` show.
struct MoreButton: View {
    @Environment(\.islandTheme) private var theme
    let title: LocalizedStringKey
    @Binding var shown: Int
    let total: Int

    var body: some View {
        if shown < total {
            Button(title) { shown += 10 }.buttonStyle(.plain).foregroundStyle(theme.accent.ink)
        }
    }
}

struct SearchField: View {
    @Binding var query: String
    var spacing: CGFloat? = nil

    var body: some View {
        HStack(spacing: spacing) {
            Image(systemName: "magnifyingglass")
            TextField("Search accounts", text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
            }
        }
    }
}

/// Dragging an account row onto a group. The key changes with the rows on
/// display, so a drag that started before a switch lands nowhere.
struct RowDrag {
    private var key = UUID().uuidString

    func token(_ row: StatusExport.Account) -> String { key + "-" + row.dashboardID.hashValue.description }

    func row(_ rows: [StatusExport.Account], in tokens: [String]) -> StatusExport.Account? {
        rows.first { tokens.contains(token($0)) }
    }
}
