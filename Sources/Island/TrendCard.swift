import SwiftUI

struct TrendCard: View {
    let window: StatusExport.Window
    let history: DashboardHistory
    let trend: DashboardTrend
    let tint: Color
    let remaining: Bool
    let fresh: Bool
    let weeklyOnly: Bool
    let state: DashboardPlan.State
    let blockers: String
    @Binding var range: ChartRange
    @Binding var minutes: Int

    private var now: Date { history.now }
    private var pace: DashboardPace {
        DashboardPace(window: window, rate: trend.rate, now: now, reliable: fresh, observedAt: trend.samples.last?.at)
    }
    private var projection: QuotaScenario? {
        guard let rate = pace.rate, state != .full else { return nil }
        return QuotaScenario(window: window, now: now, minutes: minutes, rate: rate, observedAt: trend.samples.last?.at)
    }
    private func points(_ value: Double) -> String {
        value < 0.1 ? "<0.1" : value.formatted(.number.precision(.fractionLength(0...1)))
    }
    private var eta: String {
        if state == .full { return String(localized: "Limit reached") }
        if let date = pace.exhausts { return UsagePace.clock(date, now: now) }
        return pace.rate == nil ? "—" : String(localized: "Reset before depletion")
    }
    private var message: String {
        if state == .full { return String(localized: "\(blockers) limit reached") }
        if !fresh || pace.awaitingReading { return String(localized: "Forecast paused until limits refresh") }
        if let p = projection {
            if p.reachesLimit { return String(localized: "Limit in \(max(1, Int(p.stop.rounded()))) min") }
            if p.resetsDuringTask { return String(localized: "Resets during this task. Check again after reset.") }
            let value = remaining ? 100 - IslandGlance.percent(p.endPercent/100) : IslandGlance.percent(p.endPercent/100)
            return remaining ? String(localized: "In \(minutes) min, about \(value)% remaining") :
                String(localized: "In \(minutes) min, about \(value)% used")
        }
        return trend.span > 0 ? String(localized: "Little change in the last \(trend.span) min")
                             : String(localized: "Estimates appear automatically after three readings over at least 10 minutes.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(WorkForecast.windowName(window.label)).foregroundStyle(tint).lineLimit(1)
                Text("Usage trend").lineLimit(1)
                Spacer()
                ChartRangePicker(range: $range)
            }.font(.system(size: 14, weight: .semibold))
            HStack(spacing: 12) {
                metric("Remaining", "\(100 - window.usedPercent)%", tint)
                metric("Recent pace", pace.rate.map { points($0) + " %p/h" } ?? "—")
                metric(weeklyOnly ? "Weekly depletion" : "Estimated depletion", eta, pace.exhausts != nil || state == .full ? IslandColor.warning : .white)
            }
            if history.samples.isEmpty {
                Text("No measurements in this range").foregroundStyle(DeskColor.muted).frame(height: 72)
            } else {
                HistoryPlot(history: history, tint: tint, remaining: remaining, projection: projection)
                    .frame(height: 151)
            }
            HStack(spacing: 8) {
                Image(systemName: projection == nil ? "clock" : "waveform.path.ecg").foregroundStyle(tint)
                Text(message).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if projection != nil {
                    ForEach(WorkForecast.durations, id: \.self) { n in
                        Button { minutes = n } label: {
                            Text("\(n) min").font(.system(size: 11, weight: .medium)).lineLimit(1)
                                .padding(.horizontal, 7).frame(height: 22)
                                .foregroundStyle(n == minutes ? tint : DeskColor.muted)
                                .background(n == minutes ? tint.opacity(0.12) : .clear, in: Capsule())
                        }.buttonStyle(.plain).fixedSize().accessibilityAddTraits(n == minutes ? .isSelected : [])
                    }
                }
            }
            if weeklyOnly {
                Label("Weekly only. The 5-hour limit is unknown.", systemImage: "info.circle")
                    .font(.system(size: 11)).foregroundStyle(IslandColor.warning)
            } else if let reset = window.resetAt, let budget = pace.budget {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                    Text("Resets \(UsagePace.clock(reset, now: now))")
                    Spacer()
                    Text(pace.daily ? "Daily budget" : "Hourly budget")
                    Text(points(budget) + " %p").foregroundStyle(.white)
                }.font(.system(size: 12)).foregroundStyle(DeskColor.muted)
            }
            if projection != nil {
                Text("Estimated from the last \(trend.span) min. Selected limit only.")
                    .font(.caption).foregroundStyle(DeskColor.muted)
            }
        }.padding(16)
            .background(LinearGradient(colors: [tint.opacity(0.075), .white.opacity(0.026)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16))
    }

    private func metric(_ name: LocalizedStringKey, _ value: String, _ color: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 11)).foregroundStyle(DeskColor.muted)
            Text(value).font(.system(size: 19, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HistoryPlot: View {
    let history: DashboardHistory
    let tint: Color
    let remaining: Bool
    let projection: QuotaScenario?
    @State private var probe: CGFloat?

    private func tick(_ date: Date) -> String {
        if history.range == .day || history.range == .hour {
            return UsagePace.clock(date, now: date)
        }
        return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(.ui))
    }
    private func value(_ used: Double) -> Double { remaining ? 1 - used : used }

    var body: some View {
        DashboardCanvas { ctx, size in
            let left: CGFloat = 36, top: CGFloat = 10, bottom = size.height - 25
            let right = size.width - 6
            // Reserve a separately labelled future scale, otherwise a 20-minute
            // estimate occupies less than one pixel on a month-long axis.
            let end = right - (projection == nil ? 0 : min(105, right * 0.22))
            let width = max(1, end - left)
            let height = bottom - top
            let x: (Date) -> CGFloat = { left + width * $0.timeIntervalSince(history.start) / history.range.seconds }
            let y: (Double) -> CGFloat = { bottom - height * value($0) }
            @MainActor func text(_ string: String, at point: CGPoint, anchor: UnitPoint = .center, color: Color = DeskColor.muted) {
                ctx.label(string, at: point, anchor: anchor, color: color)
            }
            func rule(_ start: CGPoint, _ stop: CGPoint, color: Color, dash: [CGFloat] = []) {
                var path = Path()
                path.move(to: start)
                path.addLine(to: stop)
                ctx.stroke(path, color: color, width: 1, dash: dash)
            }
            func dot(_ point: CGPoint, _ radius: CGFloat) {
                ctx.fill(Path(ellipseIn: CGRect(x: point.x-radius, y: point.y-radius, width: 2*radius, height: 2*radius)), color: tint)
            }
            for n in 0...2 {
                let pos = bottom - height * CGFloat(n) / 2
                rule(.init(x: left,y: pos), .init(x: right,y: pos), color: .white.opacity(0.12), dash: [3,4])
                text("\(50*n)%", at: .init(x: left-7,y: pos), anchor: .trailing)
            }
            let count = history.range == .week && width > 390 ? 7 : 4
            for i in 0...count {
                let date = history.start.addingTimeInterval(Double(i) * history.range.seconds / Double(count))
                let pos = x(date)
                rule(.init(x: pos,y: top), .init(x: pos,y: bottom), color: .white.opacity(0.06))
                text(i == count ? String(localized: "Now") : tick(date), at: .init(x: pos,y: bottom+16),
                     anchor: i == 0 ? .leading : i == count ? .trailing : .center)
            }
            for reset in history.resets + history.drops {
                let pos = x(reset)
                rule(.init(x: pos,y: top), .init(x: pos,y: bottom), color: IslandColor.warning.opacity(0.58), dash: [2,3])
            }
            var line = Path()
            var area = Path()
            var priorPoint: CGPoint?
            var previous: QuotaHistory.Sample?
            for sample in history.samples {
                let point = CGPoint(x: x(sample.at),y: y(sample.used))
                if let previous, DashboardHistory.connects(previous, sample) {
                    line.addLine(to: point)
                    if let priorPoint {
                        area.move(to: CGPoint(x: priorPoint.x,y: bottom))
                        area.addLine(to: priorPoint)
                        area.addLine(to: point)
                        area.addLine(to: CGPoint(x: point.x,y: bottom))
                        area.closeSubpath()
                    }
                } else {
                    line.move(to: point)
                    dot(point, 1.7)
                }
                previous = sample
                priorPoint = point
            }
            ctx.fill(area, colors: [tint.opacity(0.23), tint.opacity(0.015)],
                     from: CGPoint(x: left, y: top), to: CGPoint(x: left, y: bottom))
            ctx.stroke(line, color: tint, width: 2, cap: .round, join: .round)
            if probe == nil {
                let boundary = (history.resets + history.drops).max()
                if let boundary {
                    let title = history.resets.contains(boundary) ? String(localized: "Reset") : String(localized: "Usage drop")
                    let position = x(boundary)
                    let leading = end - position > 76
                    text(title, at: .init(x: position + (leading ? 5 : -5), y: top+7),
                         anchor: leading ? .leading : .trailing, color: IslandColor.warning)
                }
            }
            if let last = history.samples.last {
                let point = CGPoint(x: x(last.at),y: y(last.used))
                dot(point, 3.6)
                if let p = projection {
                    ctx.fill(Path(CGRect(x: end, y: top, width: right-end, height: height)), color: tint.opacity(0.07))
                    let next = CGPoint(x: right, y: y(p.endPercent/100))
                    text(String(localized: "Forecast"), at: .init(x: (end+right)/2, y: top+7), color: tint)
                    rule(.init(x: end,y: top), .init(x: end,y: bottom), color: tint.opacity(0.6))
                    var path = Path()
                    path.move(to: point)
                    path.addLine(to: next)
                    ctx.stroke(path, color: tint, width: 2, dash: [4, 4])
                    ctx.stroke(Path(ellipseIn: CGRect(x: right-3,y: next.y-3,width: 6,height: 6)), color: tint, width: 2)
                    text(String(localized: "+\(max(1,Int(p.stop.rounded()))) min"), at: .init(x: right,y: bottom+16), anchor: .trailing, color: tint)
                }
            }
            if let probe, probe >= left, probe <= end {
                let date = history.start.addingTimeInterval((probe-left)/width * history.range.seconds)
                let tolerance = max(900, history.range.seconds / width * 4)
                let hit = QuotaHistory.nearest(history.samples, to: date, within: tolerance)
                let stamp = hit?.at ?? date
                let position = x(stamp)
                rule(.init(x: position,y: top), .init(x: position,y: bottom), color: .white.opacity(0.6))
                if let hit { dot(.init(x: position, y: y(hit.used)), 4.5) }
                let label = stamp.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(.ui)) + " " + UsagePace.clock(stamp, now: stamp)
                let reading = hit.map { "\(IslandGlance.percent(value($0.used)))%" } ?? "—"
                let rect = CGRect(x: min(max(position - 84, left), right-168), y: top, width: 168, height: 24)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 7), color: .black.opacity(0.9))
                text(label + "   " + reading, at: .init(x: rect.midX,y: rect.midY),color: .white)
            }
        }
        .onContinuousHover { phase in
            if case .active(let location) = phase { probe = location.x } else { probe = nil }
        }
        .accessibilityLabel("Usage trend")
    }
}


struct ChartRangePicker: View {
    @Binding var range: ChartRange

    var body: some View {
        HStack(spacing: 1) {
            ForEach(ChartRange.allCases, id: \.self) { item in
                Button { range = item } label: {
                    Text(item.label).font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9).frame(height: 24)
                        .foregroundStyle(range == item ? .white : DeskColor.muted)
                        .background(range == item ? .white.opacity(0.13) : .clear, in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(range == item ? .isSelected : [])
            }
        }.padding(3).background(.black.opacity(0.22), in: Capsule()).fixedSize()
    }
}
