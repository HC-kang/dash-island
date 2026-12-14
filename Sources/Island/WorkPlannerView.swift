import SwiftUI

/// One task horizon and one selected scope. No credentials or session launches.
struct WorkPlannerView: View {
    let widget: WidgetViewModel
    let peers: [WidgetViewModel]
    var example = false
    var initialMinutes = 90
    @ObservedObject private var preferences = PreferencesStore.shared
    @ObservedObject private var monitor = WorkMonitor.shared
    @State private var minutes = 90
    @State private var scope: String?
    @State private var compare = false

    private let muted = Color(red: 0.74, green: 0.8, blue: 0.88)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { timeline in
            content(now: timeline.date)
        }
    }

    private func content(now: Date) -> some View {
        let now = example ? (widget.lastSuccessAt ?? now) : now
        let watch = monitor.watches[widget.id].flatMap { $0.end > now ? $0 : nil }
        let watching = watch != nil
        let activeEnd = watch.flatMap { $0.resetOnly ? nil : $0.end }
        let result = widget.forecast(minutes: minutes, now: now, model: scope, deadline: activeEnd)
        let scopes = Set((widget.usageSnapshot?.scopes(for: widget.vendorID) ?? []).map(\.scopeName) + [scope].compactMap { $0 })
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Task outlook").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(example ? "Example" : "Preview").font(.caption).foregroundStyle(muted)
            }
            Picker("Task length", selection: $minutes) {
                ForEach(WorkForecast.durations, id: \.self) { n in
                    Text("\(n) min").tag(n)
                }
            }.pickerStyle(.segmented).labelsHidden().disabled(watching).frame(maxWidth: .infinity, alignment: .leading)
            if !scopes.isEmpty {
                Picker("Limit", selection: $scope) {
                    Text(widget.vendorID == "agy" ? "Select a model" : "Account only").tag(nil as String?)
                    ForEach(scopes.sorted(), id: \.self) { key in Text(key).tag(Optional(key)) }
                }.disabled(watching)
            }
            WorkTimeline(result: result, now: now, end: activeEnd ?? now.addingTimeInterval(Double(minutes * 60)))
            if !example && (watching || canWatch(result)) {
                Button {
                    monitor.toggle(widget, minutes: minutes, model: scope, now: Date())
                } label: {
                    Label(watching ? String(localized: "Stop watching") : watchLabel(result),
                          systemImage: watching ? "bell.slash" : "bell")
                        .font(.system(size: 12, weight: .medium)).frame(minHeight: 28)
                }.buttonStyle(.plain).foregroundStyle(Color(red: 0.65, green: 0.81, blue: 1))
                if watching {
                    Text("Watching until \(UsagePace.clock(watch?.end ?? now, now: now)) or until you quit.").foregroundStyle(muted)
                    if monitor.denied { Text("Notifications are off. Updates appear here.").foregroundStyle(muted) }
                }
            }
            if !example, let notice = monitor.events[widget.id], notice.model == scope,
               (0...WorkForecast.maxAge).contains(now.timeIntervalSince(notice.date)), notice.event.applies(to: result) {
                HStack {
                    Text(notice.date, style: .time).monospacedDigit()
                    Text(notice.event == .danger ? "A limit may interrupt your task." : "Usage is below the limit again.")
                }.foregroundStyle(muted)
            }
            if !example && !watching && widget.vendorID != "agy" && peers.count > 1 && scope == nil {
                comparison(now: now)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Color(red: 0.97, green: 0.98, blue: 1))
        .padding(15)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.043, green: 0.059, blue: 0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.1)))
        .onAppear {
            if let watch = monitor.watches[widget.id], watch.end > now {
                minutes = watch.minutes
                scope = watch.model
            } else {
                minutes = initialMinutes
            }
        }
    }

    private func watchLabel(_ result: WorkForecast) -> String {
        if case .full = result { return String(localized: "Notify me after reset") }
        return String(localized: "Watch this task")
    }

    private func canWatch(_ result: WorkForecast) -> Bool {
        switch result {
        case .hold, .full(_, nil): return false
        case .room, .risk, .full: return true
        }
    }

    private func comparison(now: Date) -> some View {
        let allowed = preferences.comparisonIDs
        let best = WidgetViewModel.recommended(peers, allowed: allowed, minutes: minutes, now: now)
        return DisclosureGroup("Compare selected accounts", isExpanded: $compare) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Selection stays on this Mac. No automatic switching.").foregroundStyle(muted)
                ForEach(peers) { peer in
                    Toggle(isOn: Binding(get: { preferences.comparisonIDs.contains(peer.id) }, set: { on in
                        if on { preferences.comparisonIDs.insert(peer.id) }
                        else { preferences.comparisonIDs.remove(peer.id) }
                    })) {
                        HStack {
                            Text(peer.title).lineLimit(1)
                            Spacer()
                            if allowed.contains(peer.id) {
                                Text(peer.forecast(minutes: minutes, now: now).label).foregroundStyle(muted)
                            }
                        }
                    }.toggleStyle(.checkbox)
                }
                if let best {
                    Button {
                        UsageDetailPanel.shared.show(model: best, minutes: minutes)
                    } label: { Label(String(localized: "Most time: \(best.title)"), systemImage: "arrow.up.right.circle") }
                } else if !allowed.isEmpty {
                    Text("No confirmed match").foregroundStyle(muted)
                }
            }.padding(.top, 8)
        }
    }
}

struct WorkTimeline: View {
    let result: WorkForecast
    let now: Date
    let end: Date
    private let muted = Color(red: 0.74, green: 0.8, blue: 0.88)
    private let mint = Color(red: 0.51, green: 0.87, blue: 0.80)
    private let amber = Color(red: 1, green: 0.82, blue: 0.50)
    private let coral = Color(red: 1, green: 0.60, blue: 0.53)

    private func clock(_ date: Date) -> String {
        let hm = UsagePace.clock(date, now: date)
        if Calendar.current.isDate(date, inSameDayAs: now) { return hm }
        return date.formatted(.dateTime.month(.abbreviated).day().locale(.ui)) + " " + hm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch result {
            case .hold(let reason):
                headline(reason.label, color: .white)
                Text(reason == .samples ? "Requires three readings over at least 10 minutes and measurable usage." : "No forecast until current limits are confirmed.")
                    .foregroundStyle(muted)
            case .room:
                headline(result.label, color: mint)
                plot(out: end, reset: end, color: mint)
                Text("Assumes your recent pace continues.").foregroundStyle(muted)
            case .risk(let name, let out, let reset):
                headline(String(localized: "\(WorkForecast.windowName(name)) may run out at \(clock(out))"), color: amber)
                plot(out: out, reset: reset, color: amber)
                gap(out: out, reset: reset)
            case .full(_, let reset):
                headline(result.label, color: coral)
                if let reset {
                    plot(out: now, reset: reset, color: coral)
                    gap(out: now, reset: reset)
                } else {
                    Text("Reset time unavailable").foregroundStyle(muted)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Color(red: 0.97, green: 0.98, blue: 1))
        .accessibilityElement(children: .combine)
    }

    private func headline(_ label: String, color: Color) -> some View {
        Text(label).font(.system(size: 17, weight: .semibold)).foregroundStyle(color)
    }

    private func gap(out: Date, reset: Date) -> some View {
        let minutes = WorkForecast.gapMinutes(from: out, to: reset, end: end)
        return VStack(alignment: .leading, spacing: 3) {
            Text("Estimated gap: \(minutes) min").fontWeight(.medium)
            Text("Resets \(clock(reset))").foregroundStyle(muted)
            if reset < end { Text("Check again after reset").foregroundStyle(muted) }
        }
    }

    private func plot(out: Date, reset: Date, color: Color) -> some View {
        VStack(spacing: 6) {
            // Even this 10pt SwiftUI Canvas can start a large graphics working set.
            // Use the same bounded renderer as the quota and activity graphs.
            DashboardCanvas { context, size in
                let duration = end.timeIntervalSince(now)
                guard duration.isFinite, duration > 0 else { return }
                let width = size.width
                let scale = width / duration
                let start = min(width, max(0, out.timeIntervalSince(now) * scale))
                let stop = min(width, max(start, reset.timeIntervalSince(now) * scale))
                let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 5)
                context.saveGState()
                defer { context.restoreGState() }
                context.addPath(track.cgPath)
                context.clip()
                context.fill(track, color: .white.opacity(0.19))
                context.fill(Path(CGRect(x: 0, y: 0, width: start, height: size.height)), color: color)
                guard stop > start else { return }
                context.clip(to: CGRect(x: start, y: 0, width: stop - start, height: size.height))
                for x in stride(from: start - size.height, to: stop, by: 5) {
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: size.height))
                    line.addLine(to: CGPoint(x: x + size.height, y: 0))
                    context.stroke(line, color: coral, width: 2)
                }
            }.frame(height: 10).accessibilityHidden(true)
            HStack {
                Text(clock(now))
                Spacer()
                Text("Task ends \(clock(end))")
            }.foregroundStyle(Color.white.opacity(0.8)).monospacedDigit()
        }
    }
}

extension WidgetViewModel {
    /// These readings live only in the example popover. No account, disk or network access.
    static func example(at now: Date = Date(), short: Double = 0.85, weekly: Double = 0.6) -> Self {
        var history = WorkHistory()
        for i in [2, 1, 0] {
            let offset = Double(i)
            history.record(UsageSnapshot(
                primary: .init(usedFraction: max(0, short - offset * 0.05),
                               resetAt: now.addingTimeInterval(7200), kind: .fiveHour),
                secondary: .init(usedFraction: max(0, weekly - offset * 0.01),
                                 resetAt: now.addingTimeInterval(432000), kind: .weekly),
                plan: nil, fetchedAt: now.addingTimeInterval(-offset * 600), error: nil,
                ordinaryUsageAllowed: true))
        }
        return Self(usageSnapshot: history.readings.last, id: UUID(), title: "Studio", vendorID: "codex",
                    tint: .codex, primaryFraction: short, secondaryFraction: weekly, usedPrimaryFraction: short,
                    centerPercent: Int((100 * short).rounded()), burnRatio: 0, hoverWindows: [], errorCaption: nil,
                    lastSuccessAt: now, isAwaitingFirstSample: false, workHistory: history)
    }
}
