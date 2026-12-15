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
            }.onAppear { if let active { proxy.scrollTo(active) } }
            .onChange(of: active) { id in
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
            .help([row.label, book.folderName(row), tier, top?.label, activity.label, state != .incomplete ? nil : row.uniqueLogin == false ? String(localized: "Duplicate login. Check account settings.") : String(localized: "Check missing or old readings")].compactMap { $0 }.joined(separator: " / "))
    }
}

struct DashboardPlanView: View {
    @Environment(\.islandTheme) private var theme
    let row: StatusExport.Account
    let export: StatusExport
    let book: DashboardBook
    let now: Date
    let choice: String
    @Binding var minutes: Int
    let history: [String: QuotaHistory]
    let session: DashboardSession
    let example: Bool
    let select: (String) -> Void
    let edit: () -> Void
    let tickets: () -> Void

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
        let selected = plan.entries.first { $0.id == row.id }
        let risk = selected?.fit.atRisk == true || selected?.state == .full || (plan.recommendation == nil && plan.firstInterruption != nil)
        let first = plan.recommendation
        let color = risk ? IslandColor.warning : first == nil ? DeskColor.muted : theme.accent.ink
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Task").font(.callout).foregroundStyle(DeskColor.muted)
                Spacer()
                Picker("Task", selection: $minutes) {
                    ForEach(WorkForecast.durations, id: \.self) { Text("\($0) min").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 180)
            }
            if let first {
                if first.id == row.id {
                    Label("Likely to cover \(minutes) min", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(theme.accent.ink)
                    if case .likely(_, let until) = first.fit,
                       let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end,
                       until >= midnight, now.addingTimeInterval(Double(minutes * 60)) <= midnight {
                        Text("At this pace, capacity should last through today.").foregroundStyle(DeskColor.muted)
                    } else { fitLabel(first.fit) }
                } else {
                    Button { select(first.id) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Use first").foregroundStyle(theme.accent.ink)
                            HStack {
                                Text(first.row.label).font(.system(size: 21, weight: .semibold))
                                    .lineLimit(1).truncationMode(.middle).help(first.row.label)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").foregroundStyle(theme.accent.ink)
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if case .interruption(_, let at) = selected?.fit {
                        Text("Switch before \(UsagePace.clock(at, now: now))").foregroundStyle(IslandColor.warning)
                    } else if selected?.state == .full {
                        Text("Selected account at limit").foregroundStyle(IslandColor.warning)
                    } else { fitLabel(first.fit) }
                    if let reset = first.deadline, let w = first.window {
                        HStack {
                            Text("\(w.usedPercent)% used")
                            Spacer(minLength: 2)
                            Text("Resets \(date(reset))")
                        }.font(.caption).monospacedDigit().foregroundStyle(DeskColor.muted)
                    }
                }
            } else if let selected, selected.fit.atRisk {
                fitLabel(selected.fit)
                Text("No confirmed alternative").foregroundStyle(DeskColor.muted)
            } else if selected?.state == .full {
                Text("Selected account at limit").foregroundStyle(IslandColor.warning)
                if let at = plan.firstInterruption {
                    Text("Another account may run out at \(UsagePace.clock(at, now: now)).").foregroundStyle(IslandColor.warning)
                } else if let date = plan.entries.filter({ $0.state == .full }).compactMap(\.deadline).min() {
                    Text("Recheck at \(UsagePace.clock(date, now: now))")
                }
            } else if plan.firstInterruption != nil {
                Text("Depletion risk. No confirmed alternative.").foregroundStyle(IslandColor.warning)
            } else if case .checkReset(let date) = selected?.fit {
                Text("Reset during task. Recheck at \(UsagePace.clock(date, now: now))")
            } else if plan.entries.contains(where: { $0.state == .ready }) {
                Text("Not enough history to predict task fit.").foregroundStyle(DeskColor.muted)
            } else {
                Text("No confirmed fit yet. Check the limits below.").foregroundStyle(DeskColor.muted)
            }
        }.font(.system(size: 12, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
            .padding(13).background(color.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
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
                    Image(systemName: book.icon(book.profile(row).folder))
                        .foregroundStyle(book.accent(book.profile(row).folder))
                    Text([book.folderName(row), UsageOverview.name(row.vendor)].joined(separator: " / "))
                        .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Text(WorkForecast.windowName(label)).font(.callout).foregroundStyle(DeskColor.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                taskSummary(plan)
                if book.profile(row).folder == nil {
                    Button(action: edit) {
                        Label("Move to a group", systemImage: "folder.badge.plus")
                            .foregroundStyle(IslandColor.liveTeal)
                    }.buttonStyle(.plain)
                } else if let used = plan.used, plan.entries.count > 1 {
                    HStack {
                        Text(plan.basis == .absolute ? "Used by limit size" : "Used by tier weight")
                            .foregroundStyle(DeskColor.muted)
                        Spacer()
                        Text("\(used)%").fontWeight(.semibold).monospacedDigit()
                    }.font(.callout)
                }
                let others = plan.entries.filter { $0.id != plan.recommendation?.id }
                if !others.isEmpty {
                    Divider()
                    HStack {
                        Text(plan.recommendation == nil ? "Account priority" : "Other accounts").font(.headline)
                        Spacer()
                        let available = others.filter { $0.state == .ready }.count
                        Text("\(available)/\(others.count) available").font(.caption).foregroundStyle(DeskColor.muted)
                    }
                }
                ForEach(others) { e in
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
                                if e.state == .ready && e.fit != .unknown {
                                    fitLabel(e.fit)
                                }
                                if let deadline = e.deadline {
                                    Text(e.state == .full ? "Blocked until \(date(deadline))" : "Resets \(date(deadline))")
                                        .font(.caption).foregroundStyle(DeskColor.muted)
                                } else {
                                    if e.row.uniqueLogin == false {
                                        Text("Duplicate login. Check account settings.").foregroundStyle(IslandColor.warning)
                                    } else if e.row.accessDenied == true {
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
                if !plan.tickets.isEmpty {
                    Divider()
                    HStack {
                        Text("Reset passes").font(.headline)
                        Spacer()
                        Button(action: tickets) { Image(systemName: "ticket") }.buttonStyle(.plain).help("Edit reset passes")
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
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ResetFeedSettings: View {
    @ObservedObject private var feed = GlobalResetFeed.shared
    var body: some View {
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
        }.fixedSize(horizontal: false, vertical: true)
    }
}
