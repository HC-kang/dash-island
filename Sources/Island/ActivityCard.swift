import SwiftUI

/// A one-use selection. Reuse the exact chart boundaries only for the
/// original login. A refresh, new range or different account starts live.
struct ActivityJump {
    let member: String
    let login: Account?
    let range: ChartRange
    let example: Bool
    let money: Bool
    let index: Int
    let at: Date
    let activity: DashboardActivity
}

/// Key every result by the login and time range. A delayed read from a
/// previous selection must never be presented under another account.
struct ActivityCard: View {
    let account: Account?
    let example: Bool
    let row: StatusExport.Account
    let range: ChartRange
    let now: Date
    @Binding var jump: ActivityJump?
    let reload: Int
    private var memberID: String { row.dashboardID }

    private struct Key: Equatable {
        let account: Account?
        let example: Bool
        let range: ChartRange
        let reload: Int
    }
    @State private var loaded: Key?
    @State private var snapshot: ActivityInsights?

    private func insights(_ activity: DashboardActivity, at date: Date) -> ActivityInsights {
        ActivityInsights(GroupActivity(members: [memberID: row.vendor], readings: [memberID: activity],
                                       at: date, range: range))
    }
    @Environment(\.dashboardVisible) private var visible
    @State private var money = false
    @State private var interval: Int?
    @ObservedObject private var rates = ExchangeRateStore.shared
    private var key: Key { Key(account: account, example: example, range: range, reload: reload) }

    var body: some View {
        let read = interval == nil && (visible || loaded != key)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Account activity").font(.system(size: 14, weight: .semibold))
                Text(range.label).foregroundStyle(DeskColor.muted)
                Spacer()
                UnitPicker(title: "Account activity", money: $money)
            }
            if loaded != key {
                ProgressView().controlSize(.small)
            } else if let snapshot, let activity = snapshot.data.accounts[memberID] {
                if activity.total.hasData {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ActivityFormat.tokens(activity.total.tokens)).font(.title2.weight(.semibold)).monospacedDigit()
                            Text("Captured tokens, incl. cache").mutedCaption()
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(ActivityFormat.cost(activity.total)).font(.title2.weight(.semibold)).monospacedDigit()
                            Text("API equivalent, not a bill").mutedCaption()
                        }
                    }
                    UsageExplorer(snapshot: snapshot, rows: [row], example: example, money: money, interval: $interval, open: nil) { EmptyView() }
                        .id(range.rawValue)
                } else if activity.notice == nil {
                    Text("No captured calls in this period").foregroundStyle(DeskColor.muted)
                }
                if let notice = activity.notice { Text(notice).warningCaption() }
            } else {
                Text("Waiting for verified account activity").foregroundStyle(DeskColor.muted)
            }
        }.deskCard()
        .onAppear { if !example { rates.refreshIfSelected() } }
        .onChange(of: key) { _ in interval = nil }
        .task(id: read ? key : nil) {
            guard read else { return }
            let request = key
            if let selection = jump {
                jump = nil
                if selection.member == memberID, selection.login == account, selection.range == range,
                   selection.example == example, example || account != nil {
                    snapshot = insights(selection.activity, at: selection.at)
                    money = selection.money
                    loaded = request
                    interval = selection.index
                    return
                }
            }
            if example {
                snapshot = insights(.example(now: now, range: range, key: memberID), at: now)
                loaded = request
                return
            }
            guard let account else { snapshot = nil; loaded = request; return }
            let root = CredentialStore.islandURL
            while !Task.isCancelled {
                let date = Date()
                let result = await detachedRead {
                    await DashboardActivity.load(account: account, root: root, now: date, range: request.range)
                }
                guard !Task.isCancelled else { return }
                snapshot = result.map { insights($0, at: date) }
                loaded = request
                do { try await Task.sleep(for: .seconds(result == nil ? 15 : 60)) } catch { return }
            }
        }
    }
}

enum ActivityFormat {
    static func tokens(_ n: Int64) -> String {
        n.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))
    }
    /// With the unit word.
    static func tokenCount(_ n: Int64) -> String { tokens(n) + " " + String(localized: "Tokens") }
    /// Signed change of a ratio, such as "+12.5%".
    static func change(_ ratio: Double) -> String {
        ratio.formatted(.percent.precision(.fractionLength(0...1)).sign(strategy: .always()))
    }
    @MainActor static func value(_ bin: DashboardActivity.Bin, money: Bool) -> String {
        money ? cost(bin) : tokens(bin.tokens)
    }
    /// In the chosen currency. Observe `ExchangeRateStore` where this is shown.
    @MainActor static func money(_ usd: Double) -> String {
        CurrencyDisplay.format(usd: usd, currency: PreferencesStore.shared.displayCurrency,
                               krwPerUSD: ExchangeRateStore.shared.krwPerUSD)
    }
    @MainActor static func cost(_ bin: DashboardActivity.Bin) -> String {
        guard let usd = bin.usd else { return "—" }
        return money(usd) + (bin.unpriced ? "+" : "")
    }
}
