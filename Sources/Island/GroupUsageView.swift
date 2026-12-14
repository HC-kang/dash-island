import SwiftUI

struct GroupUsageView: View {
    @Environment(\.islandTheme) private var theme
    typealias Row = StatusExport.Account
    let rows: [Row]
    let book: DashboardBook
    let focus: UUID?
    let filtered: Bool
    let service: String
    let now: Date
    let generated: Date
    let example: Bool
    let reload: Int
    let accounts: [String: Account]
    let history: [String: QuotaHistory]
    let live: [String: [String: [QuotaHistory.Sample]]]
    @Binding var range: ChartRange
    let select: (String) -> Void

    private struct Request: Equatable, Sendable {
        let members: [String: String]
        let accounts: [String: Account]
        let example: Bool
        let range: ChartRange
        let reload: Int
    }

    @State private var result: (Request, GroupActivity)?
    @Environment(\.dashboardVisible) private var visible
    @State private var money = false

    private var request: Request {
        let members = Dictionary(uniqueKeysWithValues: rows.map { ($0.dashboardID, $0.vendor) })
        return Request(members: members, accounts: example ? [:] : accounts.filter { members[$0.key] != nil },
                       example: example, range: range, reload: reload)
    }

    var body: some View {
        let key = request
        let data = result?.0 == key ? result?.1 : nil
        return HStack(spacing: 0) {
            DashboardScroll(surface: theme.base.sidebar) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Account trends").font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Text(range.label).foregroundStyle(DeskColor.muted)
                    }.padding(.bottom, 8)
                    ForEach(ranked(data)) { row in
                        member(row, activity: data?.accounts[row.dashboardID], loading: data == nil)
                    }
                }.padding(18)
            }.frame(width: 302).background(theme.base.sidebar)
            Rectangle().fill(DeskColor.rule).frame(width: 1)
            DashboardScroll(surface: theme.base.paper) {
                VStack(alignment: .leading, spacing: 16) {
                    header(data)
                    if let data {
                        summary(data)
                        SubscriptionReviewView(rows: rows, history: history, activity: data, example: example,
                                               allowScenario: focus != nil && !filtered, select: select)
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
                    }
                }.padding(18)
            }
        }
        .task(id: visible ? key : nil) {
            guard visible else { return }
            let root = CredentialStore.appSupportURL.deletingLastPathComponent().appendingPathComponent("DashIsland")
            while !Task.isCancelled {
                let date = key.example ? now : Date()
                let records: [String: DashboardActivity]
                if key.example {
                    records = Dictionary(uniqueKeysWithValues: key.members.keys.map {
                        ($0, DashboardActivity.example(now: date, range: key.range, key: $0))
                    })
                } else {
                    let task = Task.detached(priority: .utility) {
                        await DashboardActivity.load(accounts: key.accounts, root: root, now: date, range: key.range)
                    }
                    records = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                }
                guard !Task.isCancelled else { return }
                result = (key, GroupActivity(members: key.members, readings: records, at: date, range: key.range))
                if key.example { return }
                do { try await Task.sleep(for: .seconds(records.count < key.members.count ? 15 : 60)) } catch { return }
            }
        }
    }

    private func ranked(_ data: GroupActivity?) -> [Row] {
        func score(_ row: Row) -> Double {
            guard let bin = data?.accounts[row.dashboardID]?.total, bin.hasData else { return -2 }
            return money ? bin.usd ?? -1 : Double(bin.tokens)
        }
        return rows.sorted { score($0) > score($1) }
    }

    private func header(_ data: GroupActivity?) -> some View {
        let title = book.folders.first { $0.id == focus }?.name ?? String(localized: "All groups")
        return HStack(spacing: 10) {
            Image(systemName: focus == nil ? "square.stack.3d.up.fill" : book.icon(focus))
                .font(.system(size: 19)).foregroundStyle(book.accent(focus))
                .frame(width: 42, height: 42).background(book.accent(focus).opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 21, weight: .semibold)).lineLimit(1).help(title)
                HStack(spacing: 6) {
                    if filtered { Text("Search results").foregroundStyle(IslandColor.warning) }
                    if !service.isEmpty { Text(UsageOverview.name(service)) }
                    if let data {
                        Text("Accounts with calls")
                        Text("\(data.reporting)/\(rows.count)").monospacedDigit()
                    }
                }.font(.caption).foregroundStyle(DeskColor.muted).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            ChartRangePicker(range: $range)
        }
    }

    @ViewBuilder private func summary(_ data: GroupActivity) -> some View {
        let total = data.combined.total
        let services = UsageOverview.services.filter { data.services[$0] != nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                metric("Captured tokens, incl. cache", total.hasData ? ActivityFormat.tokens(total.tokens) : "—")
                Spacer()
                metric("API equivalent, not a bill", ActivityFormat.cost(total))
                Spacer()
                Picker("Usage trend", selection: $money) {
                    Text("Tokens").tag(false)
                    Text("API estimate").tag(true)
                }.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
            }
            if !total.hasData {
                Text(data.partial ? "Waiting for verified account activity" : "No captured calls in this period")
                    .foregroundStyle(DeskColor.muted).frame(maxWidth: .infinity, minHeight: 88)
            } else if !money || total.usd != nil {
                GroupBars(data: data, services: services, money: money)
                    .id(range.rawValue).frame(height: 144)
            }
            if data.partial {
                Label("Partial total. Check account details.", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(IslandColor.warning)
            }
            if total.unpriced {
                Text("Models without prices are excluded from cost.").font(.caption).foregroundStyle(IslandColor.warning)
            }
        }.padding(16).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 16))
        VStack(spacing: 10) {
            ForEach(services, id: \.self) { vendor in
                if let bin = data.services[vendor]?.total {
                    HStack(spacing: 9) {
                        VendorLogoView(vendorID: vendor, size: 15)
                        Text(UsageOverview.name(vendor)).fontWeight(.medium).frame(width: 86, alignment: .leading)
                        let value = money ? bin.usd ?? 0 : Double(bin.tokens)
                        let sum = money ? total.usd ?? 0 : Double(total.tokens)
                        GeometryReader { geo in
                            Capsule().fill(DeskColor.rule).overlay(alignment: .leading) {
                                Capsule().fill(VendorLogoView.markTint(for: vendor))
                                    .frame(width: sum > 0 ? geo.size.width * min(value / sum, 1) : 0)
                            }
                        }.frame(height: 5)
                        Text(sum > 0 && bin.hasData && (!money || bin.usd != nil)
                             ? (value / sum).formatted(.percent.precision(.fractionLength(0))) : "—")
                            .font(.caption).foregroundStyle(DeskColor.muted).frame(width: 36, alignment: .trailing)
                        Text(bin.hasData ? ActivityFormat.tokens(bin.tokens) : "—")
                            .foregroundStyle(money ? DeskColor.muted : .white).frame(width: 76, alignment: .trailing)
                        Text(ActivityFormat.cost(bin)).foregroundStyle(money ? .white : DeskColor.muted)
                            .frame(width: 98, alignment: .trailing)
                    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }.padding(.horizontal, 4)
        Text("Captured calls for current members only. Quotas are shown separately by account.")
            .font(.caption).foregroundStyle(DeskColor.muted)
    }

    private func metric(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(DeskColor.muted).lineLimit(1).minimumScaleFactor(0.8)
            Text(value).font(.system(size: 25, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private func member(_ row: Row, activity: DashboardActivity?, loading: Bool) -> some View {
        let vendor = row.vendor
        let label = row.displayPeriod("")
        let windows = row.windows.filter { $0.label == label }
        return Button { select(row.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    VendorLogoView(vendorID: vendor, size: 14)
                    Text(row.label).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let tier = book.tier(row) { Text(tier).font(.caption).foregroundStyle(DeskColor.muted).lineLimit(1) }
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(DeskColor.muted)
                }
                if windows.count == 1, let w = windows.first {
                    HStack(spacing: 8) {
                        let fresh = row.current(at: now, generated: generated) && w.cached != true && w.blocked != true && (w.resetAt ?? .distantPast) > now
                        Text(WorkForecast.windowName(label)).lineLimit(1).foregroundStyle(DeskColor.muted)
                        Text("\(w.usedPercent)%").foregroundStyle(fresh ? .white : DeskColor.muted)
                        if !fresh { Image(systemName: "clock").help("Previous reading") }
                        quotaLine(row, w).frame(height: 22)
                    }.font(.caption).monospacedDigit()
                }
                if let bin = activity?.total, bin.hasData {
                    HStack {
                        Text(ActivityFormat.tokens(bin.tokens) + " " + String(localized: "Tokens"))
                        Spacer()
                        Text(ActivityFormat.cost(bin))
                        if bin.unpriced { Image(systemName: "exclamationmark.circle").foregroundStyle(IslandColor.warning) }
                    }.font(.system(size: 12, weight: .medium)).monospacedDigit()
                }
                if let notice = activity?.notice {
                    Text(notice).font(.caption).foregroundStyle(IslandColor.warning)
                } else if !loading && activity?.total.hasData != true {
                    Text(activity == nil ? "Waiting for verified account activity" : "No captured calls in this period")
                        .font(.caption).foregroundStyle(DeskColor.muted)
                }
            }.padding(.vertical, 11).overlay(alignment: .bottom) { Rectangle().fill(DeskColor.rule).frame(height: 1) }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func quotaLine(_ row: Row, _ window: StatusExport.Window) -> some View {
        let id = row.dashboardID, label = window.label
        let color = VendorLogoView.markTint(for: row.vendor)
        let plot = DashboardHistory(example ? DashboardHistory.example(window, now: now) : history[id]?.samples[label] ?? [],
                                    live: example ? DashboardTrend.example(window, now: now) : live[id]?[label] ?? [],
                                    window: window, latest: example ? now : row.lastSuccessAt, now: now, range: range)
        return DashboardCanvas { ctx, size in
            func point(_ s: QuotaHistory.Sample) -> CGPoint {
                CGPoint(x: 2 + (size.width - 4) * s.at.timeIntervalSince(plot.start) / plot.range.seconds,
                        y: 2 + (size.height - 4) * (1 - s.used))
            }
            var path = Path()
            var previous: QuotaHistory.Sample?
            var connected = false
            for sample in plot.samples {
                let p = point(sample)
                if let previous, DashboardHistory.connects(previous, sample) {
                    path.addLine(to: p)
                    connected = true
                } else {
                    if let previous, !connected {
                        let dot = point(previous)
                        ctx.fill(Path(ellipseIn: CGRect(x: dot.x-1, y: dot.y-1, width: 2, height: 2)), color: color)
                    }
                    connected = false
                    path.move(to: p)
                }
                previous = sample
            }
            ctx.stroke(path, color: color, width: 1.5)
            if let last = plot.samples.last {
                let p = point(last)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x-2, y: p.y-2, width: 4, height: 4)), color: color)
            }
        }
    }
}

private struct GroupBars: View {
    let data: GroupActivity
    let services: [String]
    let money: Bool
    @State private var hover: Int?

    private func stamp(_ index: Int) -> String {
        let at = data.at.addingTimeInterval(data.range.seconds * (Double(index) / Double(data.range.bins) - 1))
        let time = UsagePace.clock(at, now: at)
        if data.range == .hour { return time }
        return at.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(.ui)) + " " + time
    }

    var body: some View {
        let bins = data.combined.bins
        func amount(_ bin: DashboardActivity.Bin) -> Double { money ? bin.usd ?? 0 : Double(bin.tokens) }
        let peak = bins.filter { !money || $0.usd != nil }.max { amount($0) < amount($1) } ?? DashboardActivity.Bin()
        let maxValue = max(0.000001, amount(peak))
        return VStack(spacing: 6) {
            HStack {
                if let hover, bins.indices.contains(hover) {
                    let bin = bins[hover]
                    Text(stamp(hover) + " – " + stamp(hover + 1))
                    Spacer()
                    if bin.hasData {
                        Text(ActivityFormat.tokens(bin.tokens) + " " + String(localized: "Tokens") + "    " + ActivityFormat.cost(bin))
                            .foregroundStyle(.white)
                    } else { Text("No captured calls in this period") }
                } else {
                    Text("Usage trend").fontWeight(.medium)
                    Spacer()
                    Text("Peak")
                    Text(money ? ActivityFormat.cost(peak) : ActivityFormat.tokens(peak.tokens))
                }
            }.lineLimit(1).minimumScaleFactor(0.7)
            GeometryReader { geo in
                let stride = geo.size.width / CGFloat(bins.count)
                DashboardCanvas { ctx, size in
                    for y in [0, size.height / 2, size.height] {
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: y))
                        line.addLine(to: CGPoint(x: size.width, y: y))
                        ctx.stroke(line, color: DeskColor.rule, width: 1, dash: [3, 4])
                    }
                    for i in bins.indices {
                        var bottom = size.height
                        let x = stride * (Double(i) + 0.11)
                        let width = stride * 0.78
                        let height = size.height * amount(bins[i]) / maxValue
                        if height == 0 { continue }
                        ctx.saveGState()
                        defer { ctx.restoreGState() }
                        let rect = CGRect(x: x, y: bottom-height, width: width, height: height)
                        ctx.addPath(Path(roundedRect: rect, cornerRadius: min(3, width/3)).cgPath)
                        ctx.clip()
                        ctx.setAlpha(hover == nil || hover == i ? 1 : 0.44)
                        for vendor in services {
                            guard let part = data.services[vendor]?.bins[i] else { continue }
                            let h = size.height * amount(part) / maxValue
                            guard h > 0 else { continue }
                            bottom -= h
                            ctx.fill(Path(CGRect(x: x, y: bottom, width: width, height: h)),
                                     color: VendorLogoView.markTint(for: vendor))
                        }
                    }
                }.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let point) = phase, stride > 0 {
                            hover = min(bins.count-1, max(0, Int(point.x / stride)))
                        } else { hover = nil }
                    }
            }
            HStack {
                Text(stamp(0))
                Spacer()
                Text(data.range == .hour ? "5 min bins" : data.range == .day ? "Hourly" : data.range == .week ? "3 hour bins" : "Daily")
                Spacer()
                Text(stamp(bins.count))
            }
        }.font(.caption).monospacedDigit().foregroundStyle(DeskColor.muted)
    }
}
