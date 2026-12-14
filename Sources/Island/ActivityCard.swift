import SwiftUI

/// Key every result by the login and time range. A delayed read from a
/// previous selection must never be presented under another account.
struct ActivityCard: View {
    let account: Account?
    let example: Bool
    let memberID: String
    let range: ChartRange
    let now: Date
    let tint: Color

    private struct Key: Equatable {
        let account: Account?
        let example: Bool
        let range: ChartRange
    }
    @State private var loaded: Key?
    @State private var activity: DashboardActivity?
    @State private var sampledAt: Date?
    @Environment(\.dashboardVisible) private var visible
    @State private var money = false
    @State private var hover: CGFloat?
    private var key: Key { Key(account: account, example: example, range: range) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Account activity").font(.system(size: 14, weight: .semibold))
                Text(range.label).foregroundStyle(DeskColor.muted)
                Spacer()
                Picker("Account activity", selection: $money) {
                    Text("Tokens").tag(false)
                    Text("API estimate").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if loaded != key {
                ProgressView().controlSize(.small)
            } else if let activity {
                if activity.total.tokens > 0 || activity.total.usd != nil {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ActivityFormat.tokens(activity.total.tokens)).font(.title2.weight(.semibold)).monospacedDigit()
                            Text("Captured tokens, incl. cache").font(.caption).foregroundStyle(DeskColor.muted)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(ActivityFormat.cost(activity.total)).font(.title2.weight(.semibold)).monospacedDigit()
                            Text("API equivalent, not a bill").font(.caption).foregroundStyle(DeskColor.muted)
                        }
                    }
                    plot(activity).frame(height: 72)
                    if activity.total.unpriced {
                        Text("Models without prices are excluded from cost.").font(.caption).foregroundStyle(IslandColor.warning)
                    }
                } else if activity.notice == nil {
                    Text("No captured calls in this period").foregroundStyle(DeskColor.muted)
                }
                if let notice = activity.notice { Text(notice).font(.caption).foregroundStyle(IslandColor.warning) }
            } else {
                Text("Waiting for verified account activity").foregroundStyle(DeskColor.muted)
            }
        }.padding(16).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 16))
        .task(id: visible ? key : nil) {
            guard visible else { return }
            let request = key
            if example {
                activity = DashboardActivity.example(now: now, range: range, key: memberID)
                loaded = request
                return
            }
            guard let account else { activity = nil; loaded = request; return }
            let root = CredentialStore.appSupportURL.deletingLastPathComponent().appendingPathComponent("DashIsland")
            while !Task.isCancelled {
                let date = Date()
                let task = Task.detached(priority: .utility) {
                    await DashboardActivity.load(account: account, root: root, now: date, range: request.range)
                }
                let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled else { return }
                sampledAt = date
                activity = result
                loaded = request
                do { try await Task.sleep(for: .seconds(result == nil ? 15 : 60)) } catch { return }
            }
        }
    }

    private func plot(_ activity: DashboardActivity) -> some View {
        let values = activity.bins.map { money ? ($0.usd ?? 0) : Double($0.tokens) }
        let peak = max(values.max() ?? 0, 0.000001)
        let count = values.count
        return GeometryReader { geo in
            let stride = max(1, geo.size.width / CGFloat(count))
            let index = hover.map { min(count-1, max(0, Int($0 / stride))) }
            VStack(spacing: 5) {
                DashboardCanvas { ctx, size in
                    for (i, value) in values.enumerated() {
                        let h = max(1, size.height * value / peak)
                        let box = CGRect(x: stride * (Double(i)+0.1), y: size.height-h, width: stride*0.8, height: h)
                        ctx.fill(Path(roundedRect: box, cornerRadius: min(h/2, 2)),
                                 color: value > 0 ? tint.opacity(i == index ? 1 : 0.72) : .white.opacity(0.14))
                    }
                }
                if let index {
                    let bin = activity.bins[index]
                    HStack {
                        Text(stamp(index) + " – " + stamp(index+1))
                        Spacer()
                        Text(ActivityFormat.tokens(bin.tokens) + "   " + ActivityFormat.cost(bin))
                    }
                } else {
                    HStack {
                        Text(stamp(0))
                        Spacer()
                        Text(range == .hour ? "5 min bins" : range == .day ? "Hourly" : range == .week ? "3 hour bins" : "Daily")
                        Spacer()
                        Text(stamp(count))
                    }
                }
            }.font(.caption).monospacedDigit().foregroundStyle(DeskColor.muted)
                .onContinuousHover { phase in
                    if case .active(let at) = phase { hover = at.x } else { hover = nil }
                }
        }
    }
    private func stamp(_ index: Int) -> String {
        let date = (example ? now : sampledAt ?? now).addingTimeInterval(range.seconds * (Double(index) / Double(range.bins) - 1))
        return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(.ui)) + " " + UsagePace.clock(date, now: date)
    }
}

enum ActivityFormat {
    static func tokens(_ n: Int64) -> String {
        n.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))
    }
    static func cost(_ bin: DashboardActivity.Bin) -> String {
        bin.usd.map { CurrencyDisplay.format(usd: $0, currency: .usd, krwPerUSD: nil) } ?? "—"
    }

}
