import SwiftUI

struct DashboardRail: View {
    static let cardWidth: CGFloat = 134
    static let gap: CGFloat = 11
    static let cardStride = cardWidth + gap
    let rows: [StatusExport.Account]
    let book: DashboardBook
    let anchor: StatusExport.Account?
    let choice: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var active: String? { anchor?.id }
    let now: Date
    let current: (StatusExport.Account) -> Bool
    let token: (StatusExport.Account) -> String
    let move: (StatusExport.Account, UUID?) -> Void
    let select: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            DashboardScroll(axis: .horizontal, surface: .black) {
                HStack(spacing: Self.gap) {
                    ForEach(rows, id: \.id) { row in
                        dial(row)
                            .draggable(token(row)) { Text(row.label).padding(10).background(.black, in: Capsule()) }
                            .contextMenu {
                                Text("Move to")
                                ForEach(book.folders) { folder in
                                    Button(folder.name) { move(row, folder.id) }
                                }
                                Button("Unassigned") { move(row, nil) }
                            }
                            .id(row.id)
                    }
                }.padding(.horizontal, 18).padding(.vertical, 9)
            }.onChange(of: active) { id in
                if let id { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { proxy.scrollTo(id) } }
            }
        }.frame(height: 168).background(.black)
    }

    private func dial(_ row: StatusExport.Account) -> some View {
        let chosen = row.id == active
        let period = anchor?.displayPeriod(choice)
        let label = row.displayPeriod(row.vendor == anchor?.vendor ? period ?? "" : "")
        let index = row.windows.firstIndex { $0.label == label }
        let top = index.map { row.windows[$0] }
        let (state, _) = row.dashboardState(label: label, current: current(row), now: now)
        let fresh = current(row) && top?.cached != true && top?.blocked != true &&
            (top?.resetAt.map { $0 > now } ?? true)
        let burn = row.dialBurn(current: fresh, now: now)
        let activity = DialActivity.signal(call: row.recentCallAt, increase: row.lastIncreaseAt, at: now)
        let color = state == .incomplete ? IslandColor.warning : state == .full ? IslandColor.critical : IslandColor.liveTeal
        // Keep the focused period on the outer arc even for a fourth model limit.
        let others = row.windows.enumerated().filter { $0.offset != index }
            .map { Double($0.element.usedPercent) / 100 }
        let tier = book.tier(row) ?? String(localized: "Tier unknown")
        return Button { select(row.id) } label: {
            VStack(spacing: 3) {
                ZStack {
                    if let top {
                        GaugeRingView(primaryFraction: Double(top.usedPercent) / 100, secondaryFraction: others.first,
                                      tertiaryFraction: others.dropFirst().first, centerPercent: top.usedPercent,
                                      burnRatio: burn, tint: VendorTint(rawValue: row.vendor) ?? .neutral, size: 96,
                                      centerLabel: top.label.count > 6 ? String(localized: "Model") : WorkForecast.windowName(top.label),
                                      dashboard: true, activity: activity)
                            // Animate changes to measured burn only. A continuous wobble
                            // redraws every dial even when the readings are unchanged.
                            .opacity(fresh ? 1 : 0.64)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.42), value: burn)
                    } else { Image(systemName: "questionmark.circle").font(.largeTitle).foregroundStyle(.secondary) }
                }.frame(height: 94).offset(y: 3)
                Text(row.label).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DialText.account).truncationMode(.middle)
                Text(tier).font(.system(size: 11)).foregroundStyle(DialText.detail)
            }.lineLimit(1).frame(width: Self.cardWidth - 12, height: 145).padding(.horizontal, 6)
                .overlay(alignment: .topLeading) { VendorLogoView(vendorID: row.vendor, size: 13).padding(11) }
                .overlay(alignment: .topTrailing) {
                    VStack(spacing: 62) {
                        Circle().fill(color).frame(width: 6, height: 6)
                        DialActivityMark(activity: activity)
                    }.frame(width: 16).padding(.top, 12).padding(.trailing, 8)
                }
                .background(DialSurface(selected: chosen, highlighted: false, radius: 18, activity: activity))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
            .help([row.label, book.folderName(row), tier, top?.label, activity.label, state != .incomplete ? nil : String(localized: "Check missing or old readings")].compactMap { $0 }.joined(separator: " / "))
    }
}

struct DashboardPlanView: View {
    @Environment(\.islandTheme) private var theme
    let row: StatusExport.Account
    let export: StatusExport
    let book: DashboardBook
    let now: Date
    @Binding var choice: String
    @Binding var minutes: Int
    let history: [String: QuotaHistory]
    let session: DashboardSession
    let example: Bool
    let select: (String) -> Void
    let edit: () -> Void
    let tickets: () -> Void

    private func count(_ plan: DashboardPlan, _ state: DashboardPlan.State, _ title: LocalizedStringKey, _ tint: Color) -> some View {
        let n = plan.entries.filter { $0.state == state }.count
        return VStack(spacing: 4) {
            Text("\(n)").font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(n == 0 ? .white.opacity(0.4) : tint)
            Text(title).font(.system(size: 11)).foregroundStyle(DeskColor.muted).lineLimit(1).minimumScaleFactor(0.85)
        }.frame(maxWidth: .infinity).padding(.vertical, 8).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func statusIcon(_ e: DashboardPlan.Entry) -> some View {
        if e.state == .full {
            Image(systemName: "clock").foregroundStyle(IslandColor.critical)
        } else if e.state == .incomplete {
            Image(systemName: "questionmark.circle").foregroundStyle(IslandColor.warning)
        } else {
            switch e.fit {
            case .likely: Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent.ink)
            case .interruption: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(IslandColor.warning)
            default: Image(systemName: "clock").foregroundStyle(DeskColor.muted)
            }
        }
    }

    @ViewBuilder private func fitLabel(_ fit: TaskFit) -> some View {
        switch fit {
        case .interruption(let name, let date):
            Text("\(WorkForecast.windowName(name)) may run out at \(UsagePace.clock(date, now: now))").foregroundStyle(IslandColor.warning)
        case .checkReset(let date):
            Text("Recheck at \(UsagePace.clock(date, now: now))").foregroundStyle(DeskColor.muted)
        case .unknown:
            Text("Not enough recent usage").foregroundStyle(DeskColor.muted)
        case .likely(let name, let until):
            Text("\(WorkForecast.windowName(name)) allows work until about \(UsagePace.clock(until, now: now))").foregroundStyle(theme.accent.ink)
        }
    }

    private func taskSummary(_ plan: DashboardPlan) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Task").font(.headline)
                Spacer()
                Picker("Task", selection: $minutes) {
                    ForEach(WorkForecast.durations, id: \.self) { Text("\($0) min").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 183)
            }
            if let first = plan.recommendation {
                Button { select(first.id) } label: {
                    HStack {
                        Image(systemName: "arrow.up.right.circle.fill")
                        Text("Use first")
                        Text(first.row.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(theme.accent.ink)
                if let current = plan.entries.first(where: { $0.id == row.id }),
                   case .interruption(_, let at) = current.fit {
                    Text("Switch before \(UsagePace.clock(at, now: now))").foregroundStyle(IslandColor.warning)
                } else { fitLabel(first.fit) }
            } else if plan.entries.contains(where: { $0.fit.atRisk }) {
                Text("Depletion risk. No confirmed alternative.").foregroundStyle(IslandColor.warning)
            } else if plan.entries.allSatisfy({ $0.state == .full }), let date = plan.entries.compactMap(\.deadline).min() {
                Text("Recheck at \(UsagePace.clock(date, now: now))")
            } else {
                Text("No confirmed fit yet. Check the limits below.").foregroundStyle(DeskColor.muted)
            }
        }.font(.system(size: 12, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
            .padding(10).background(theme.accent.color.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
    }

    private var labels: [String] {
        var seen = Set<String>()
        return (row.windows.map(\.label) + [label]).filter { seen.insert($0).inserted }
    }
    private var label: String { row.displayPeriod(choice) }
    private func date(_ value: Date) -> String {
        value.formatted(.dateTime.month(.abbreviated).day().locale(.ui)) + " " + UsagePace.clock(value, now: value)
    }
    var body: some View {
        let plan = DashboardPlan(book: book, export: export, anchor: row, label: label, now: now,
                                 minutes: minutes, history: history, session: session, example: example)
        DashboardScroll(surface: theme.base.sidebar) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Group plan").font(.system(size: 18, weight: .semibold))
                    Spacer()
                    Picker("Limit", selection: Binding(get: { label }, set: { choice = $0 })) {
                        ForEach(labels, id: \.self) { name in Text(WorkForecast.windowName(name)).tag(name) }
                    }.labelsHidden().frame(maxWidth: 135)
                }
                Text([book.folderName(row), UsageOverview.name(row.vendor)].joined(separator: " / "))
                    .fontWeight(.medium).foregroundStyle(VendorLogoView.markTint(for: row.vendor)).lineLimit(1)
                if book.profile(row).folder == nil {
                    Button(action: edit) {
                        Label("Move to a group", systemImage: "folder.badge.plus")
                            .foregroundStyle(IslandColor.liveTeal)
                    }.buttonStyle(.plain)
                } else if let used = plan.used {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(used)%").font(.system(size: 29, weight: .medium, design: .rounded)).monospacedDigit()
                        Text(plan.basis == .absolute ? "Used by limit size" : "Used by tier weight").foregroundStyle(.secondary)
                    }
                    GeometryReader { proxy in
                        Capsule().fill(.white.opacity(0.1)).overlay(alignment: .leading) {
                            Capsule().fill(IslandColor.liveTeal).frame(width: proxy.size.width * CGFloat(used) / 100)
                        }
                    }.frame(height: 5)
                }
                if book.profile(row).folder != nil {
                    HStack(spacing: 8) {
                        count(plan, .ready, "Available now", IslandColor.liveTeal)
                        count(plan, .full, "Exhausted", IslandColor.critical)
                        count(plan, .incomplete, "Unverified", IslandColor.warning)
                    }
                }
                taskSummary(plan)
                Divider()
                Text("Account priority").font(.headline)
                ForEach(plan.entries) { e in
                    Button { select(e.id) } label: {
                        HStack(alignment: .top, spacing: 9) {
                            statusIcon(e)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(e.row.label).lineLimit(1).truncationMode(.middle)
                                    Text(book.tier(e.row) ?? String(localized: "Tier unknown")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if let w = e.window { Text("\(w.usedPercent)%").monospacedDigit() }
                                    if plan.basis == .relative, let capacity = e.capacity {
                                        Text("× \(Int(capacity))").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                if e.state == .ready {
                                    fitLabel(e.fit)
                                }
                                if let deadline = e.deadline {
                                    Text(e.state == .full ? "Blocked until \(date(deadline))" : "Resets \(date(deadline))")
                                        .font(.caption).foregroundStyle(DeskColor.muted)
                                    if let daily = e.dailyPoints(at: now) {
                                        Text("Even pace: \(daily) points/day").font(.caption).foregroundStyle(.secondary)
                                    }
                                } else {
                                    if e.row.accessDenied == true {
                                        Text("Service blocked usage").foregroundStyle(IslandColor.warning)
                                    } else if let missing = e.row.missingPair, e.row.current(at: now, generated: export.generatedAt) {
                                        Text("\(WorkForecast.windowName(missing)) limit not reported").font(.caption).foregroundStyle(IslandColor.warning)
                                    } else {
                                        Text("Check missing or old readings").font(.caption)
                                    }
                                    if let reset = e.window?.resetAt, reset > now {
                                        Text("Resets \(date(reset))").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Divider()
                HStack {
                    Text("Reset passes").font(.headline)
                    Spacer()
                    Button(action: tickets) { Image(systemName: "ticket") }.buttonStyle(.plain).help("Edit reset passes")
                }
                if plan.tickets.isEmpty {
                    Text(row.passes == nil ? "No pass information" : "No reported passes").foregroundStyle(.secondary)
                }
                ForEach(plan.tickets) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.pass.scope.title).fontWeight(.semibold)
                            Text("× \(item.pass.count)").monospacedDigit()
                            Spacer()
                            if item.manual { Text("Manual").font(.caption).foregroundStyle(.secondary) }
                        }
                        Text([item.entry.row.label, item.pass.expiry.map { String(localized: "Expires \(date($0))") } ?? String(localized: "Expiry unknown")].joined(separator: " / "))
                            .foregroundStyle(.secondary)
                        Text(plan.advice(item)).foregroundStyle(IslandColor.warning)
                    }.font(.system(size: 12))
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ResetFeedButton: View {
    @ObservedObject private var feed = GlobalResetFeed.shared
    @State private var show = false
    var body: some View {
        Button { show.toggle() } label: {
            Label("Codex Reset", systemImage: feed.enabled ? "bell.fill" : "bell")
        }.buttonStyle(.plain).foregroundStyle(feed.enabled ? IslandColor.liveTeal : .white.opacity(0.8))
            .popover(isPresented: $show) {
                VStack(alignment: .leading, spacing: 13) {
                    Text("Codex Reset").font(.title2.bold())
                    Toggle("Watch global resets", isOn: Binding(get: { feed.enabled }, set: feed.set))
                    Text("Checks codex-reset.com every 15 minutes while the app runs. No account data is sent. A report does not confirm a personal reset.")
                        .foregroundStyle(.secondary)
                    if let date = feed.latest {
                        Text("Last global report").font(.headline)
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let checked = feed.checked { Text("Checked \(checked.formatted(date: .omitted, time: .shortened))") }
                    if feed.failed { Text("Feed unavailable. Retrying in 15 minutes.").foregroundStyle(.orange) }
                    if feed.enabled && feed.denied { Text("Notifications disabled in macOS").foregroundStyle(.orange) }
                    Link("codex-reset.com", destination: GlobalResetFeed.url)
                }.fixedSize(horizontal: false, vertical: true).frame(width: 300).padding(20)
            }
    }
}
