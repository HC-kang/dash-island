import SwiftUI
import UniformTypeIdentifiers

private struct ActivityBars: View {
    let data: GroupActivity
    let services: [String]
    let money: Bool
    @Binding var interval: Int?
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
                    Text(interval == nil ? "Select a bar to inspect" : "Viewing a pinned interval")
                    Spacer()
                    Text(money && data.combined.total.unpriced ? "Priced peak" : "Peak")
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
                    let chartHeight = max(0, size.height - (money && data.combined.total.unpriced ? 7 : 0))
                    for i in bins.indices {
                        var bottom = chartHeight
                        let x = stride * (Double(i) + 0.11)
                        let width = stride * 0.78
                        let height = chartHeight * amount(bins[i]) / maxValue
                        if interval == i {
                            ctx.fill(Path(roundedRect: CGRect(x: x - 1, y: 0, width: width + 2, height: bottom),
                                          cornerRadius: 3), color: .white.opacity(0.13))
                        }
                        if money && bins[i].unpriced {
                            let marker = CGRect(x: x + width / 2 - 2, y: size.height - 4, width: 4, height: 4)
                            ctx.fill(Path(ellipseIn: marker), color: IslandColor.warning)
                        }
                        if height == 0 { continue }
                        ctx.saveGState()
                        defer { ctx.restoreGState() }
                        let rect = CGRect(x: x, y: bottom-height, width: width, height: height)
                        ctx.addPath(Path(roundedRect: rect, cornerRadius: min(3, width/3)).cgPath)
                        ctx.clip()
                        ctx.setAlpha((hover ?? interval) == nil || hover == i || interval == i ? 1 : 0.36)
                        for vendor in services {
                            guard let part = data.services[vendor]?.bins[i] else { continue }
                            let h = chartHeight * amount(part) / maxValue
                            guard h > 0 else { continue }
                            bottom -= h
                            ctx.fill(Path(CGRect(x: x, y: bottom, width: width, height: h)),
                                     color: VendorLogoView.markTint(for: vendor))
                        }
                    }
                }.contentShape(Rectangle())
                    .onTapGesture { point in
                        guard stride > 0 else { return }
                        let i = min(bins.count - 1, max(0, Int(point.x / stride)))
                        interval = interval == i ? nil : i
                    }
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

/// Both units belong to one immutable chart snapshot. A SwiftUI picker
/// transition must never render the previous unit with the new formatter.
struct ActivityInsights {
    let data: GroupActivity
    private let tokenSpike: UsageAnalysis.Surge?
    private let costSpike: UsageAnalysis.Surge?

    init(_ data: GroupActivity) {
        self.data = data
        tokenSpike = UsageAnalysis.surge(data, money: false)
        costSpike = UsageAnalysis.surge(data, money: true)
    }

    func spike(money: Bool) -> UsageAnalysis.Surge? {
        money ? costSpike : tokenSpike
    }
}

/// Pins a time bucket while the surrounding dashboard continues to refresh
/// quotas. The parent suspends the activity scan until selection clears.
struct UsageExplorer<Projects: View>: View {
    let snapshot: ActivityInsights
    private var data: GroupActivity { snapshot.data }
    let rows: [StatusExport.Account]
    let example: Bool
    let money: Bool
    @Binding var interval: Int?
    let open: ((String) -> Void)?
    @ViewBuilder let projects: () -> Projects
    @Environment(\.islandTheme) private var theme
    @State private var inspect: UsageAnalysis.Key?
    @State private var expanded: UsageAnalysis.Key?
    @State private var showModels = false
    @State private var limit = 3
    @State private var failed = false

    var body: some View {
        let report = UsageAnalysis(data: data, rows: rows, interval: interval, money: money)
        let peak = UsageAnalysis.peak(data, money: money)
        let services = UsageOverview.services.filter { data.services[$0] != nil }
        VStack(alignment: .leading, spacing: 10) {
            if data.combined.total.hasData {
                ActivityBars(data: data, services: services, money: money, interval: $interval)
                    .frame(height: open == nil ? 109 : 132)
            }
            if money && data.combined.total.unpriced {
                Label("Rankings and shares use priced records only. Dots mark price gaps.", systemImage: "circle.fill")
                    .font(.caption).foregroundStyle(IslandColor.warning)
            }
            if let surge = snapshot.spike(money: money), interval == nil || interval == surge.index,
               let line = report.lines.first(where: { $0.id == surge.id }) {
                surgeButton(surge, line: line)
            }
            Divider()
            HStack(spacing: 7) {
                if let index = interval {
                    step(-1, index)
                    Text(window(report)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.72)
                    step(1, index)
                    Spacer(minLength: 0)
                    Button { interval = nil } label: {
                        Label("Full period", systemImage: "xmark.circle.fill")
                    }.buttonStyle(.plain).foregroundStyle(theme.accent.ink).fixedSize()
                } else {
                    if open == nil {
                        Text("By model").fontWeight(.semibold)
                    } else {
                        Button { showModels.toggle() } label: {
                            HStack(spacing: 7) {
                                Image(systemName: showModels ? "chevron.down" : "chevron.right").font(.caption)
                                Text("By account and model").fontWeight(.semibold)
                                Text("\(report.lines.count)").foregroundStyle(DeskColor.muted)
                            }.frame(height: 26).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityValue(showModels ? Text("Expanded") : Text("Collapsed"))
                    }
                    Spacer(minLength: 0)
                    if let peak {
                        Button { interval = peak } label: {
                            Label("Inspect peak", systemImage: "chart.bar.xaxis")
                                .foregroundStyle(theme.accent.ink).padding(.horizontal, 9).frame(height: 26)
                                .background(theme.accent.color.opacity(0.11), in: Capsule())
                        }.buttonStyle(.plain).fixedSize()
                    }
                }
                Button { export(report) } label: {
                    Image(systemName: "square.and.arrow.down").frame(width: 26, height: 26)
                }.buttonStyle(DashboardHeaderButton()).help("Save breakdown as CSV")
                    .accessibilityLabel("Save breakdown as CSV").disabled(report.lines.isEmpty)
            }.font(.system(size: 12, weight: .medium))
            if interval != nil {
                if report.total.hasData {
                    HStack(spacing: 12) {
                        Text(ActivityFormat.tokens(report.total.tokens) + " " + String(localized: "Tokens"))
                        Text(ActivityFormat.cost(report.total))
                        Spacer(minLength: 0)
                        if let change = report.change(money: money) {
                            Text("vs previous interval").font(.caption).foregroundStyle(DeskColor.muted)
                            Text(change.formatted(.percent.precision(.fractionLength(0...1)).sign(strategy: .always())))
                                .foregroundStyle(theme.accent.ink)
                        }
                    }.fontWeight(.semibold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                } else {
                    Text("No captured calls in this period").foregroundStyle(DeskColor.muted)
                }
            }
            if report.total.unpriced || (!money && data.combined.total.unpriced) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                    if report.total.unpriced {
                        Text("\(ActivityFormat.tokens(report.unpricedTokens)) tokens excluded from the estimate. No price available.")
                    } else { Text("Models without prices are excluded from cost.") }
                }.font(.caption).foregroundStyle(IslandColor.warning)
            }
            if interval != nil && report.total.hasData { projects() }
            if let driver = report.largestIncrease(money: money), let prior = driver.prior {
                let name = open == nil ? driver.model : driver.account + " / " + driver.model
                let before = money ? ActivityFormat.cost(prior) : ActivityFormat.tokens(prior.tokens)
                let after = money ? ActivityFormat.cost(driver.volume.amount) : ActivityFormat.tokens(driver.volume.amount.tokens)
                Button {
                    expanded = driver.id
                    if let rank = report.lines.firstIndex(where: { $0.id == driver.id }) { limit = max(limit, rank + 1) }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Largest increase among models in both intervals", systemImage: "arrow.up.right")
                            .font(.caption).foregroundStyle(theme.accent.ink)
                        HStack {
                            Text(name).lineLimit(1).truncationMode(.middle).help(name)
                            Spacer()
                            Text(before + " → " + after).monospacedDigit().fixedSize()
                        }.fontWeight(.medium)
                    }.padding(11).background(theme.accent.color.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain)
            }
            if !report.lines.isEmpty, open == nil || interval != nil || showModels {
                LazyVStack(spacing: 1) {
                    ForEach(report.lines.prefix(limit)) { line in
                        detail(line, total: report.total)
                    }
                    if report.lines.count > 3 {
                        Button {
                            limit = limit < report.lines.count ? min(limit + 12, report.lines.count) : 3
                        } label: {
                            HStack {
                                Text(limit >= report.lines.count ? "Show fewer" : "Show more models")
                                if limit < report.lines.count { Text("\(limit)/\(report.lines.count)").monospacedDigit() }
                                Image(systemName: limit >= report.lines.count ? "chevron.up" : "chevron.down")
                            }.font(.caption).foregroundStyle(DeskColor.muted).frame(maxWidth: .infinity)
                                .frame(height: 26).contentShape(Rectangle())
                        }.buttonStyle(DashboardHeaderButton())
                    }
                }
            }
        }
        .onChange(of: interval) { index in
            expanded = inspect
            limit = 3
            if let key = inspect, let index {
                let slice = UsageAnalysis(data: data, rows: rows, interval: index, money: money)
                if let rank = slice.lines.firstIndex(where: { $0.id == key }) { limit = max(3, rank + 1) }
            }
            inspect = nil
        }
        .onChange(of: money) { _ in
            expanded = nil
            limit = 3
        }
        .alert("Could not save the report.", isPresented: $failed) { Button("OK") {} }
    }

    private func surgeButton(_ signal: UsageAnalysis.Surge, line: UsageAnalysis.Line) -> some View {
        let name = open == nil ? line.model : line.account + " / " + line.model
        let step = data.range.seconds / Double(data.range.bins)
        let start = data.at.addingTimeInterval(-data.range.seconds + Double(signal.index) * step)
        let date = start.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().locale(.ui))
        func amount(_ value: Double) -> String {
            if money { return ActivityFormat.cost(.init(usd: value)) }
            return ActivityFormat.tokens(Int64(clamping: UInt64(value)))
        }
        return Button {
            if interval == signal.index {
                expanded = line.id
                let slice = UsageAnalysis(data: data, rows: rows, interval: interval, money: money)
                if let rank = slice.lines.firstIndex(where: { $0.id == line.id }) { limit = max(limit, rank + 1) }
            } else {
                inspect = line.id
                interval = signal.index
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 17)).foregroundStyle(IslandColor.warning)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(money ? "API estimate spike" : "Token spike").foregroundStyle(IslandColor.warning)
                        Text(name).lineLimit(1).truncationMode(.middle).help(name)
                    }.fontWeight(.semibold)
                    Text("\(date) / median of \(signal.count) prior active intervals")
                        .font(.caption).foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text(amount(signal.baseline) + " → " + amount(signal.observed))
                    .monospacedDigit().fontWeight(.semibold).fixedSize()
                Image(systemName: interval == nil ? "chevron.right" : "chevron.down")
                    .font(.caption2).foregroundStyle(DeskColor.muted)
            }.font(.system(size: 12)).padding(11)
                .background(IslandColor.warning.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }

    private func step(_ delta: Int, _ index: Int) -> some View {
        Button { interval = index + delta } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 22, height: 26).contentShape(Rectangle())
        }.buttonStyle(DashboardHeaderButton())
            .accessibilityLabel(delta < 0 ? "Previous interval" : "Next interval")
            .disabled(!data.combined.bins.indices.contains(index + delta))
    }

    private func window(_ report: UsageAnalysis) -> String {
        func stamp(_ date: Date, day: Bool) -> String {
            let prefix = day ? date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(.ui)) + " " : ""
            return prefix + UsagePace.clock(date, now: date)
        }
        let crossDay = !Calendar.current.isDate(report.start, inSameDayAs: report.end)
        return stamp(report.start, day: true) + " – " + stamp(report.end, day: crossDay)
    }

    private func detail(_ line: UsageAnalysis.Line, total: DashboardActivity.Bin) -> some View {
        let selected = expanded == line.id
        let bin = line.volume.amount
        let value = bin.value(money)
        let sum = total.value(money) ?? 0
        let fraction = value.flatMap { sum > 0 ? min(1, $0 / sum) : nil }
        let color = VendorLogoView.markTint(for: line.vendor)
        return VStack(spacing: 5) {
            HStack(spacing: 5) {
                Button {
                    expanded = selected ? nil : line.id
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: selected ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(DeskColor.muted).frame(width: 9)
                        VendorLogoView(vendorID: line.vendor, size: 15)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.model).fontWeight(.medium).truncationMode(.middle).help(line.model)
                            if open != nil {
                                Text(line.account).font(.caption).foregroundStyle(DeskColor.muted)
                                    .truncationMode(.middle).help(line.account)
                            }
                        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if let fraction {
                            GeometryReader { g in
                                Capsule().fill(DeskColor.rule).overlay(alignment: .leading) {
                                    Capsule().fill(color).frame(width: g.size.width * fraction)
                                }
                            }.frame(minWidth: 28, idealWidth: 72, maxWidth: 104, minHeight: 4, maxHeight: 4)
                        }
                        Text(fraction.map { $0 > 0 && $0 < 0.01 ? "<1%" : $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
                            .foregroundStyle(DeskColor.muted).frame(width: 35, alignment: .trailing)
                        Text(ActivityFormat.tokens(bin.tokens)).foregroundStyle(money ? DeskColor.muted : .white)
                            .frame(width: 62, alignment: .trailing)
                        Text(ActivityFormat.cost(bin)).foregroundStyle(bin.unpriced ? IslandColor.warning : money ? .white : DeskColor.muted)
                            .frame(width: 85, alignment: .trailing)
                    }.font(.system(size: 12)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.74)
                        .frame(height: open == nil ? 32 : 42).padding(.horizontal, 5).contentShape(Rectangle())
                }.buttonStyle(DashboardHeaderButton(selected: selected)).help("Show input, output and cache tokens")
                if let open {
                    Button { open(line.id.account) } label: {
                        Image(systemName: "arrow.up.right").font(.caption).frame(width: 26, height: 34).contentShape(Rectangle())
                    }.buttonStyle(DashboardHeaderButton()).help("View account in dashboard")
                        .accessibilityLabel("View account in dashboard")
                }
            }
            if selected {
                let t = line.volume.tokens
                HStack(spacing: 8) {
                    component("Input", t.input)
                    component("Output", t.output)
                    component("Cache write", t.cacheWrite)
                    component("Cache read", t.cacheRead)
                    component("Records", Int64(line.volume.records))
                }.padding(.horizontal, 13).padding(.vertical, 8)
            }
        }
    }

    private func component(_ title: LocalizedStringKey, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(DeskColor.muted)
            Text(ActivityFormat.tokens(value)).monospacedDigit().help(value.formatted())
        }.lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func export(_ report: UsageAnalysis) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = example ? "Dash-Island-Example.csv" : "Dash-Island-Usage.csv"
        guard let window = UsageOverviewWindow.shared.window else { return }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do { try report.csv(example: example).write(to: url, options: .atomic) }
            catch { failed = true }
        }
    }
}
