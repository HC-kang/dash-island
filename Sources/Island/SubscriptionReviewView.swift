import SwiftUI

struct SubscriptionReviewView: View {
    let rows: [StatusExport.Account]
    let book: DashboardBook
    let history: [String: QuotaHistory]
    let now, generated: Date
    let example: Bool
    let allowScenario: Bool
    let select: (String) -> Void
    @Environment(\.islandTheme) private var theme
    @State private var expanded = false

    private typealias Item = SubscriptionReview.Renewal

    var body: some View {
        let items = rows.filter { $0.windows.filter { $0.label == "wk" }.count == 1 }.map {
            Item(row: $0, archive: history[$0.dashboardID], now: now, example: example)
        }
        let candidates = items.filter { $0.review(now: now, generated: generated, book: book, example: example) }
        let pair = allowScenario && !example ? SubscriptionReview.pair(items, now: now, generated: generated, book: book) : nil
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Review before renewal", systemImage: "calendar.badge.clock").font(.headline)
                    Spacer()
                    Text("Last 30 days").foregroundStyle(DeskColor.muted).font(.caption)
                }
                if let pair {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("One fewer subscription?").fontWeight(.semibold).foregroundStyle(theme.accent.ink)
                        Text("\(pair.candidate.row.label) + \(pair.peer.row.label) used at most \(pair.peak)% of one weekly limit.")
                        Text("Check short limits, model access and overlapping work before changing plans.")
                            .foregroundStyle(DeskColor.muted)
                    }.fixedSize(horizontal: false, vertical: true)
                }
                if candidates.isEmpty {
                    let count = items.filter { $0.history.cycles.count >= 2 }.count
                    Text("\(count) of \(items.count) accounts have two recorded weeks. No renewal flags yet.")
                        .foregroundStyle(DeskColor.muted)
                } else {
                    ForEach(candidates) { line($0) }
                    Text("Below 30% for at least two consecutive weeks and this week. Check other uses before renewing.")
                        .foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("Weekly allowance review", isExpanded: $expanded) {
                    if expanded {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(items) { item in line(item) }
                            Text("Weekly evidence rule").foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
                        }.padding(.top, 8)
                    }
                }
            }.font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                .padding(16).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func line(_ item: Item) -> some View {
        Button { select(item.row.id) } label: {
            HStack(spacing: 9) {
                VendorLogoView(vendorID: item.row.vendor, size: 15)
                Text(item.row.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                if let tier = item.row.plan { Text(tier).foregroundStyle(DeskColor.muted) }
                Spacer(minLength: 4)
                if let peak = item.history.cycles.map(\.used).max() {
                    ForEach(item.history.cycles, id: \.end) { cycle in
                        Capsule().fill(DeskColor.rule).frame(width: 6, height: 22)
                            .overlay(alignment: .bottom) {
                                Capsule().fill(theme.accent.ink).frame(width: 6, height: 22 * cycle.used)
                            }.help(cycle.end.formatted(date: .abbreviated, time: .omitted) + "  \(IslandGlance.percent(cycle.used))%")
                    }
                    Text("Peak \(IslandGlance.percent(peak))% in \(item.history.cycles.count) weeks").monospacedDigit()
                } else { Text("Waiting for reset history").foregroundStyle(DeskColor.muted) }
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(DeskColor.muted)
            }.lineLimit(1).minimumScaleFactor(0.8).frame(minHeight: 24).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
