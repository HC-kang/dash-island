import SwiftUI

struct SubscriptionReviewView: View {
    let rows: [StatusExport.Account]
    let book: DashboardBook
    let history: [String: QuotaHistory]
    let activity: GroupActivity
    let example: Bool
    let allowScenario: Bool
    let select: (String) -> Void
    @Environment(\.islandTheme) private var theme

    private struct Item: Identifiable {
        let row: StatusExport.Account
        let review: SubscriptionReview
        let scenario: SubscriptionReview
        var id: String { row.dashboardID }
    }

    private var items: [Item] {
        rows.enumerated().compactMap { index, row in
            guard row.windows.filter({ $0.label == "wk" }).count == 1 else { return nil }
            let stats = example ? SubscriptionReview.example(index, now: activity.at)
                : SubscriptionReview(samples: history[row.dashboardID]?.samples["wk"] ?? [], now: activity.at)
            guard let window = row.windows.first(where: { $0.label == "wk" }) else { return nil }
            let trusted = history[row.dashboardID]?.comparable(row, window: window, allowLegacy: false) ?? []
            return Item(row: row, review: stats, scenario: example ? stats : SubscriptionReview(samples: trusted, now: activity.at))
        }
    }

    var body: some View {
        let accounts = items
        let measured = accounts.filter { !$0.review.cycles.isEmpty }
        if !accounts.isEmpty {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text("Weekly allowance review").font(.headline)
                    Spacer()
                    Text("Last 30 days").foregroundStyle(DeskColor.muted).font(.caption)
                }
                if measured.isEmpty {
                    Text("Waiting for a reading within 30 minutes before reset and one after. Missing weeks are skipped.")
                        .foregroundStyle(DeskColor.muted).font(.callout)
                } else {
                    ForEach(measured) { item in
                        let review = item.review
                        let used = review.mean ?? 0
                        Button { select(item.row.id) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    VendorLogoView(vendorID: item.row.vendor, size: 13)
                                    Text(item.row.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                    if review.underused {
                                        Text("Below 30% each week").foregroundStyle(theme.accent.ink)
                                    }
                                    Spacer()
                                    Text("\(review.cycles.count) cycles").foregroundStyle(DeskColor.muted)
                                    Text("~\(IslandGlance.percent(1 - used))% unused").monospacedDigit()
                                }
                                GeometryReader { g in
                                    Capsule().fill(DeskColor.rule).overlay(alignment: .leading) {
                                        Capsule().fill(theme.accent.color).frame(width: g.size.width * used)
                                    }
                                }.frame(height: 4)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if allowScenario {
                        ForEach(UsageOverview.services, id: \.self) { vendor in
                            let peers = accounts.filter { $0.row.vendor == vendor }
                            if peers.count == rows.filter({ $0.vendor == vendor }).count,
                               SubscriptionReview.comparable(peers.map(\.row), book: book),
                               let n = SubscriptionReview.equalCapacityCount(peers.map(\.scenario)), n < peers.count {
                                Label("\(UsageOverview.name(vendor)): peak weekly volume fits \(n) of \(peers.count) equal allowances.",
                                      systemImage: "chart.bar.xaxis").foregroundStyle(theme.accent.ink)
                                Text("Assumes equal quotas. Short limits and model restrictions may require more accounts.")
                                    .foregroundStyle(DeskColor.muted)
                            }
                        }
                    }
                    Text("Bars show average usage before reset. Only measured weeks are included.")
                        .foregroundStyle(DeskColor.muted)
                }
            }.font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                .padding(16).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}
