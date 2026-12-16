import SwiftUI

struct QuotaReplayView: View {
    let rows: [StatusExport.Account]
    let book: DashboardBook
    let now: Date
    let generated: Date
    let example: Bool
    let history: [String: QuotaHistory]
    let minutes: Int
    let select: (String, String) -> Void
    @State private var fable = false
    @Environment(\.islandTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("What if the busiest stretch of the last 7 days repeats?")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if rows.contains(where: { $0.vendor == "claude" }) {
                    Toggle("Claude Fable", isOn: $fable).toggleStyle(.switch).controlSize(.small)
                }
            }
            if rows.isEmpty { Text("All accounts excluded").foregroundStyle(DeskColor.muted) }
            VStack(spacing: 0) {
                ForEach(rows, id: \.dashboardID) { row in
                    let target = fable && row.vendor == "claude" ? "Fable" : row.displayPeriod("")
                    let result = QuotaReplay.assess(row, label: target, minutes: minutes, now: now,
                                                    generated: generated, history: history[row.dashboardID], example: example)
                    Button { select(row.id, target) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 7) {
                                VendorLogoView(vendorID: row.vendor, size: 15)
                                Text(row.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                                Text(book.folderName(row)).foregroundStyle(DeskColor.muted).font(.caption).lineLimit(1)
                                Spacer(minLength: 5)
                                if let tier = book.tier(row) { Text(tier).font(.caption).foregroundStyle(DeskColor.muted).lineLimit(1) }
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(DeskColor.muted)
                            }
                            if row.uniqueLogin == false {
                                Text("Duplicate login. Check account settings.").foregroundStyle(IslandColor.warning)
                            } else if result == .refresh, !row.current(at: now, generated: generated),
                               row.accessDenied != true, let history = history[row.dashboardID],
                               row.windows.filter({ $0.label == target }).count == 1,
                               let w = row.windows.first(where: { $0.label == target }),
                               let peak = QuotaReplay.peak(history.comparable(row, window: w, allowLegacy: true),
                                                           vendor: row.vendor, label: target, now: now, minutes: minutes) {
                                HStack {
                                    Text(WorkForecast.windowName(target)).lineLimit(1).truncationMode(.middle)
                                    Text("Past peak +\(peak.points) pp")
                                    Spacer()
                                    Label("Refresh to see remaining quota", systemImage: "clock")
                                }.font(.system(size: 12)).foregroundStyle(DeskColor.muted)
                                PeakTime(peak: peak, conditional: false)
                            } else {
                                ReplayVerdict(result: result, now: now)
                            }
                        }.padding(.vertical, 13).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("View account in dashboard")
                    if row.dashboardID != rows.last?.dashboardID { Divider() }
                }
            }.padding(.horizontal, 15).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 14))
            Text("Each account uses its own largest observed increase per limit. Only the tightest margin is shown. This is a scenario, not a forecast.")
                .font(.caption).foregroundStyle(DeskColor.muted)
            Text("Intervals may be up to 15 min shorter. Gaps over 30 min, resets and flat intervals are excluded. Model limits apply only when selected.")
                .font(.caption).foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ReplayVerdict: View {
    let result: QuotaReplay
    let now: Date
    var compact = false
    @Environment(\.islandTheme) private var theme

    var body: some View {
        Group {
            switch result {
            case .measured(let margin): measured(margin)
            case .reset(let time):
                Label("Reset during task. Recheck at \(UsagePace.clock(time, now: now))", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(IslandColor.warning)
            case .full(let key):
                Label("\(WorkForecast.windowName(key)) limit reached", systemImage: "exclamationmark.circle")
                    .foregroundStyle(IslandColor.critical)
            case .refresh:
                Text("Check the latest limits before replaying.").foregroundStyle(DeskColor.muted)
            case .missing(let label):
                Text("No comparable increase for \(WorkForecast.windowName(label)) yet.").foregroundStyle(DeskColor.muted)
            }
        }.font(.system(size: 12)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }

    private func measured(_ margin: QuotaReplay.Margin) -> some View {
        let w = margin.window, peak = margin.peak
        let color = margin.remaining > 0 ? theme.accent.ink : IslandColor.warning
        return VStack(alignment: .leading, spacing: 7) {
            if compact {
                Text("If the busiest recorded stretch repeats").foregroundStyle(DeskColor.muted)
            }
            HStack(spacing: 6) {
                Text(WorkForecast.windowName(w.label)).lineLimit(1).truncationMode(.middle)
                Text("\(w.usedPercent)% used").foregroundStyle(DeskColor.muted)
                Text("Peak +\(peak.points) pp").foregroundStyle(color)
                Spacer(minLength: 2)
                Group {
                    if margin.remaining > 0 { Text("\(margin.remaining)% left") }
                    else if margin.remaining == 0 { Text("At limit") }
                    else { Text("\(-margin.remaining) pp short") }
                }.fontWeight(.semibold).foregroundStyle(color).fixedSize()
            }
            if !compact {
                GeometryReader { g in
                    let width = g.size.width / 100
                    HStack(spacing: 0) {
                        Rectangle().fill(.white.opacity(0.38)).frame(width: CGFloat(w.usedPercent) * width)
                        Rectangle().fill(color).frame(width: CGFloat(min(100 - w.usedPercent, peak.points)) * width)
                        Spacer(minLength: 0)
                    }.background(DeskColor.rule).clipShape(Capsule())
                }.frame(height: 5).accessibilityHidden(true)
            }
            PeakTime(peak: peak, conditional: margin.conditional)
        }
    }
}

private struct PeakTime: View {
    let peak: QuotaReplay.Peak
    let conditional: Bool

    var body: some View {
        let start = peak.start.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().locale(.ui))
        let duration = Int(peak.end.timeIntervalSince(peak.start) / 60)
        HStack(spacing: 6) {
            Text("7-day replay / \(start) for \(duration) min")
            if conditional { Text("Assumes unchanged limits") }
        }.font(.caption).foregroundStyle(DeskColor.muted)
    }
}
