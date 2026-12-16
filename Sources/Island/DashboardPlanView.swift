import SwiftUI

struct DashboardRail: View {
    static let cardWidth: CGFloat = 134
    static let gap: CGFloat = 11
    static let cardStride = cardWidth + gap
    let rows: [StatusExport.Account]
    let book: DashboardBook
    let anchor: StatusExport.Account?
    let plan: DashboardPlan?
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
        let period = plan?.label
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
        let warning = plan?.entries.first { $0.row.dashboardID == row.dashboardID }?.fit.atRisk == true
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
                HStack(spacing: 5) {
                    if book.needsGroupLabel(row, among: rows) {
                        let folder = book.profile(row).folder
                        HStack(spacing: 3) {
                            Image(systemName: book.icon(folder)).font(.system(size: 9))
                            Text(book.folderName(row)).truncationMode(.middle)
                        }.foregroundStyle(book.accent(folder)).layoutPriority(1)
                    }
                    Text(tier).foregroundStyle(DialText.detail)
                }.font(.system(size: 11)).frame(maxWidth: Self.cardWidth - 18)
            }.lineLimit(1).frame(width: Self.cardWidth - 12, height: 145).padding(.horizontal, 6)
                .overlay(alignment: .topLeading) { VendorLogoView(vendorID: row.vendor, size: 13).padding(11) }
                .overlay(alignment: .topTrailing) {
                    VStack(spacing: 62) {
                        if warning {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10)).foregroundStyle(IslandColor.warning)
                                .frame(width: 10, height: 6).accessibilityLabel("Task may be interrupted")
                        } else { Circle().fill(color).frame(width: 6, height: 6) }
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
    let plan: DashboardPlan
    private var book: DashboardBook { plan.book }
    private var now: Date { plan.now }
    @Binding var minutes: Int
    let history: [String: QuotaHistory]
    let session: DashboardSession
    let example: Bool
    let eligible: Set<String>
    let refreshing: Bool
    let refresh: () -> Void
    @State private var showPasses = false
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

    private func peerName(_ peer: StatusExport.Account) -> String {
        book.needsGroupLabel(peer, among: export.accounts)
            ? book.folderName(peer) + " / " + peer.label : peer.label
    }

    private func taskSummary(_ entry: DashboardPlan.Entry, alternative: DashboardPlan.Entry?) -> some View {
        let end = now.addingTimeInterval(Double(minutes * 60))
        let tint = entry.state == .full ? IslandColor.critical :
            entry.fit.atRisk ? IslandColor.warning : entry.fit.isLikely ? theme.accent.ink : DeskColor.muted
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Task").foregroundStyle(DeskColor.muted)
                Spacer()
                Picker("Task", selection: $minutes) {
                    ForEach(WorkForecast.durations, id: \.self) { Text("\($0) min").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 163)
            }
            VStack(alignment: .leading, spacing: 7) {
                verdict(entry, end: end, tint: tint)
                if entry.fit.isLikely, row.vendor == "claude", label != "Fable",
                   row.dashboardState(label: "Fable", current: row.current(at: now, generated: export.generatedAt), now: now)
                    .1.contains(where: { $0.label == "Fable" }) {
                    Text("Fable limit reached").font(.caption).foregroundStyle(IslandColor.warning)
                }
            }
            if let alternative {
                Button { select(alternative.id) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "arrow.triangle.branch").foregroundStyle(theme.accent.ink)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Alternative for \(minutes) min").font(.caption).foregroundStyle(DeskColor.muted)
                            Text(verbatim: peerName(alternative.row)).font(.system(size: 15, weight: .semibold))
                                .lineLimit(1).truncationMode(.middle).help(peerName(alternative.row))
                        }
                        Spacer(minLength: 0)
                        if let usage = alternative.window?.usedPercent {
                            Text("\(usage)% used").font(.caption).foregroundStyle(DeskColor.muted).fixedSize()
                        }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(theme.accent.ink)
                    }.padding(10).background(theme.accent.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help("View account in dashboard")
            } else if entry.state == .full || entry.fit.atRisk {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No confirmed alternative").font(.caption).foregroundStyle(DeskColor.muted)
                    if let peer = plan.nextInterruption(excluding: entry.id) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.caption)
                            Text(verbatim: peerName(peer.entry.row)).lineLimit(1).truncationMode(.middle)
                                .help(peerName(peer.entry.row))
                            Spacer(minLength: 0)
                            Text("Expected depletion at \(UsagePace.clock(peer.date, now: now))").fixedSize()
                        }.foregroundStyle(IslandColor.warning)
                    } else if plan.entries.count == 2,
                              let peer = plan.entries.first(where: { $0.id != entry.id && $0.state == .incomplete }) {
                        Button { select(peer.id) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "questionmark.circle")
                                Text(verbatim: peerName(peer.row)).lineLimit(1).truncationMode(.middle)
                                    .help(peerName(peer.row))
                                Spacer(minLength: 0)
                                Text("Check status").fixedSize()
                                Image(systemName: "chevron.right").font(.caption)
                            }.foregroundStyle(DeskColor.muted).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("View account in dashboard")
                    }
                }
            }
        }.font(.system(size: 12, weight: .medium)).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .padding(14).background(tint.opacity(0.065), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(tint.opacity(0.16)))
    }

    private func headline(_ title: LocalizedStringKey, _ icon: String, _ tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(tint).font(.system(size: 15, weight: .medium))
            Text(title).font(.system(size: 18, weight: .semibold, design: .rounded))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func verdict(_ entry: DashboardPlan.Entry, end: Date, tint: Color) -> some View {
        if entry.state == .full {
            let blocks = entry.blocked.sorted().map(WorkForecast.windowName).joined(separator: ", ")
            headline("\(blocks) limit reached", "pause.circle.fill", tint)
            if let reset = entry.deadline {
                Text("Recheck at \(date(reset))").foregroundStyle(DeskColor.muted)
            }
        } else {
            switch entry.fit {
            case .likely(let key, _):
                headline("Room until \(UsagePace.clock(end, now: now))", "checkmark.circle.fill", tint)
                Text("At the current pace / \(WorkForecast.windowName(key))").foregroundStyle(DeskColor.muted)
            case .interruption(let key, let out):
                headline("Expected depletion at \(UsagePace.clock(out, now: now))", "exclamationmark.triangle.fill", tint)
                let fraction = min(1, max(0, out.timeIntervalSince(now) / Double(minutes * 60)))
                GeometryReader { g in
                    let width = g.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(tint.opacity(0.2)).frame(height: 4)
                        Capsule().fill(tint).frame(width: width * fraction, height: 4)
                        Circle().fill(tint).frame(width: 8, height: 8).offset(x: max(0, width - 8) * fraction)
                    }.frame(height: 8)
                }.frame(height: 8).accessibilityHidden(true)
                HStack {
                    Text(WorkForecast.windowName(key)).foregroundStyle(tint)
                    Spacer()
                    Text("Task ends \(UsagePace.clock(end, now: now))").foregroundStyle(DeskColor.muted)
                }
            case .checkReset(let at):
                headline("Reset during task", "clock.arrow.circlepath", tint)
                Text("Recheck at \(UsagePace.clock(at, now: now))").foregroundStyle(DeskColor.muted)
            case .unknown:
                fallback(entry)
            }
        }
    }

    @ViewBuilder private func fallback(_ entry: DashboardPlan.Entry) -> some View {
        let comparison = entry.comparison(minutes: minutes, now: now, generated: export.generatedAt,
                                          history: history[row.dashboardID], session: session)
        if case .reset(let at) = comparison {
            headline("Reset during task", "clock.arrow.circlepath", DeskColor.muted)
            Text("Recheck at \(UsagePace.clock(at, now: now))").foregroundStyle(DeskColor.muted)
        } else if case .measured(let margin) = comparison {
            let w = margin.window
            let span = Int(margin.peak.end.timeIntervalSince(margin.peak.start) / 60)
            let tint = margin.remaining > 0 ? DeskColor.muted : IslandColor.warning
            headline("\(WorkForecast.windowName(w.label))  \(100 - w.usedPercent)% left", "clock.arrow.circlepath", tint)
            Text("7-day high over \(span) min / +\(margin.peak.points) pp").foregroundStyle(DeskColor.muted)
            Group {
                if margin.remaining > 0 {
                    Text("Same usage and limit: \(margin.remaining)% left")
                } else if margin.remaining == 0 {
                    Text("Same usage and limit: at limit")
                } else {
                    Text("Same usage and limit: \(-margin.remaining) pp short")
                }
            }.foregroundStyle(margin.remaining > 0 ? Color.primary : tint)
        } else if entry.state == .ready, let w = entry.window {
            headline("\(WorkForecast.windowName(w.label))  \(100 - w.usedPercent)% left", "gauge.medium", DeskColor.muted)
            Text("Too little data to estimate task duration.").foregroundStyle(DeskColor.muted)
        } else {
            headline("Forecast pending", "clock", DeskColor.muted)
            issue(entry)
            if !example, row.accessDenied != true, row.uniqueLogin != false, row.health != "error" {
                Button(action: refresh) {
                    Label("Refresh limits", systemImage: "arrow.clockwise")
                        .foregroundStyle(theme.accent.ink).padding(.vertical, 3)
                }.buttonStyle(.plain).disabled(refreshing)
            }
        }
    }

    @ViewBuilder private func issue(_ e: DashboardPlan.Entry) -> some View {
        if e.row.uniqueLogin == false {
            Text("Duplicate login. Check account settings.").foregroundStyle(IslandColor.warning)
        } else if e.row.accessDenied == true {
            Text("Service blocked usage").foregroundStyle(IslandColor.warning)
        } else if let missing = e.row.missingPair, e.row.current(at: now, generated: export.generatedAt) {
            Text("\(WorkForecast.windowName(missing)) limit not reported").foregroundStyle(IslandColor.warning)
        } else {
            Text("Check missing or old readings").foregroundStyle(DeskColor.muted)
        }
    }

    private var label: String { plan.label }
    private func date(_ value: Date) -> String {
        value.formatted(.dateTime.month(.abbreviated).day().locale(.ui)) + " " + UsagePace.clock(value, now: value)
    }
    var body: some View {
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
                let selected = plan.entries.first { $0.id == row.id }
                let alternative = selected.flatMap { plan.alternative(to: $0, eligible: eligible, example: example) }
                if let selected { taskSummary(selected, alternative: alternative) }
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
                let others = plan.entries.filter { $0.id != row.id && $0.id != alternative?.id }
                if !others.isEmpty {
                    Divider()
                    HStack {
                        Text("Other accounts").font(.headline)
                        Text(others.count.formatted()).foregroundStyle(DeskColor.muted)
                    }
                }
                ForEach(others) { e in
                    Button { select(e.id) } label: {
                        HStack(alignment: .top, spacing: 9) {
                            statusIcon(e)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(e.row.label).lineLimit(1).truncationMode(.middle).help(e.row.label)
                                    Text(book.tier(e.row) ?? String(localized: "Tier unknown"))
                                        .font(.caption).foregroundStyle(DeskColor.muted).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if let w = e.window { Text("\(w.usedPercent)%").monospacedDigit() }
                                    if plan.basis == .relative, let capacity = e.capacity {
                                        Text("× \(Int(capacity))").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Group {
                                    if e.state == .incomplete { issue(e) }
                                    else if e.state == .full, let deadline = e.deadline {
                                        Text("Blocked until \(date(deadline))").foregroundStyle(IslandColor.critical)
                                    } else if e.fit == .unknown, let reset = e.deadline {
                                        Text("Resets \(date(reset))").foregroundStyle(DeskColor.muted)
                                    } else { fitLabel(e.fit) }
                                }.font(.system(size: 12))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                let passes = plan.tickets
                if !passes.isEmpty {
                    Divider()
                    DisclosureGroup(isExpanded: $showPasses) {
                        passList(passes, plan: plan).padding(.top, 9)
                    } label: {
                        HStack(spacing: 7) {
                            Label("Reset passes", systemImage: "ticket").font(.system(size: 13, weight: .medium))
                            Spacer()
                            if let expiry = passes.compactMap(\.pass.expiry).first(where: { $0 > now }) {
                                Text("Expires \(date(expiry))").font(.caption)
                                    .foregroundStyle(expiry.timeIntervalSince(now) <= 86400 ? IslandColor.warning : DeskColor.muted)
                            }
                        }
                    }
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func passList(_ passes: [DashboardPlan.Ticket], plan: DashboardPlan) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(passes) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.pass.scope.title).fontWeight(.semibold)
                        Text("× \(item.pass.count)").monospacedDigit()
                        Spacer()
                        if item.manual { Text("Manual").font(.caption).foregroundStyle(.secondary) }
                    }
                    Text([item.entry.row.label, item.pass.expiry.map { String(localized: "Expires \(date($0))") } ?? String(localized: "Expiry unknown")].joined(separator: " / "))
                        .foregroundStyle(DeskColor.muted)
                    Text(plan.advice(item)).foregroundStyle(IslandColor.warning)
                }
            }
            Button(action: tickets) { Label("Edit reset passes", systemImage: "pencil") }
                .buttonStyle(.plain).foregroundStyle(theme.accent.ink)
        }.font(.system(size: 12))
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
