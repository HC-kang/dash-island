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
    let session: DashboardSession
    let groupsAvailable: Bool
    let refreshing: Bool
    let refresh: () -> Void
    @Binding var minutes: Int
    @Binding var range: ChartRange
    @Binding var jump: ActivityJump?

    private struct Request: Equatable, Sendable {
        let members: [String: String]
        let accounts: [String: Account]
        let example: Bool
        let range: ChartRange
        let reload: Int
    }

    private struct LoadKey: Equatable {
        let request: Request
        let revision: Int
        let interval: Int?
    }
    @State private var recent: (Request, RecentWork)?
    @State private var showSessions = false
    @State private var sessionRevision = 0
    @State private var sessionSnapshot: (LoadKey, GroupActivity, SessionUsage)?
    @State private var result: (Request, ActivityInsights)?
    @Environment(\.dashboardVisible) private var visible
    let planning: Bool
    @State private var showReplay = false
    @State private var showServices = false
    @Binding var excluded: Set<String>
    @Binding var preferFable: Set<String>
    let openAccount: (String, String) -> Void
    private func select(_ id: String) { openAccount(id, "") }
    @State private var money = false
    @State private var interval: Int?
    @ObservedObject private var rates = ExchangeRateStore.shared

    private var request: Request {
        let members = Dictionary(uniqueKeysWithValues: rows.map { ($0.dashboardID, $0.vendor) })
        return Request(members: members, accounts: example ? [:] : accounts.filter { members[$0.key] != nil },
                       example: example, range: range, reload: reload)
    }

    var body: some View {
        let key = request
        let snapshot = result?.0 == key ? result?.1 : nil
        let data = snapshot?.data
        // A selection made through accessibility can arrive while obscured.
        // Resolve it once from disk. Only repeat while the window is visible.
        let enrich = showSessions && !planning && data != nil
        let detailKey = LoadKey(request: key, revision: sessionRevision, interval: interval)
        let readRecent = !planning && (visible || data == nil)
        let read = readRecent && interval == nil
        return HStack(spacing: 0) {
            DashboardScroll(surface: theme.base.sidebar) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(planning ? "Available pool" : "Account trends").font(.system(size: 16, weight: .semibold))
                        Spacer()
                        if planning && !excluded.isEmpty {
                            Button("Include all") { excluded.removeAll() }.buttonStyle(.plain)
                                .foregroundStyle(theme.accent.ink)
                        } else if !planning {
                            Text(range.label).foregroundStyle(DeskColor.muted)
                        }
                    }.padding(.bottom, 8)
                    ForEach(planning ? rows : ranked(data)) { row in
                        if planning {
                            let skipped = excluded.contains(row.dashboardID)
                            HStack(spacing: 10) {
                                Button {
                                    if skipped { excluded.remove(row.dashboardID) }
                                    else { excluded.insert(row.dashboardID) }
                                } label: {
                                    Image(systemName: skipped ? "circle" : "checkmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundStyle(skipped ? DeskColor.muted : theme.accent.ink)
                                        .frame(width: 22, height: 36).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                    .help(skipped ? "Include in allocation" : "Leave out of allocation")
                                    .accessibilityLabel(Text(row.label))
                                    .accessibilityValue(skipped ? Text("Excluded") : Text("Included"))
                                member(row, activity: nil, loading: false).opacity(skipped ? 0.62 : 1).allowsHitTesting(true)
                            }
                        } else {
                            member(row, activity: data?.accounts[row.dashboardID], loading: data == nil)
                        }
                    }
                }.padding(18)
            }.id(planning).frame(width: 302).background(theme.base.sidebar)
            Rectangle().fill(DeskColor.rule).frame(width: 1)
            DashboardScroll(surface: theme.base.paper) {
                VStack(alignment: .leading, spacing: 16) {
                    header(data)
                    if !example {
                        InterruptionWarning(rows: rows, now: now) { id, backup in
                            if backup { minutes = 20 }
                            select(id)
                        }
                    }
                    if planning && !groupsAvailable {
                        Label("Cannot read groups", systemImage: "exclamationmark.circle")
                            .foregroundStyle(IslandColor.warning)
                    } else if planning {
                        TaskAllocationView(rows: rows, book: book, now: now, generated: generated, minutes: minutes,
                                           history: history, session: session, accounts: accounts, excluded: excluded,
                                           example: example, refreshing: refreshing, refresh: refresh, preferFable: $preferFable, select: openAccount)
                        DisclosureGroup("Work replay", isExpanded: $showReplay) {
                            if showReplay {
                                QuotaReplayView(rows: rows.filter { !excluded.contains($0.dashboardID) }, book: book,
                                                now: now, generated: generated, example: example,
                                                history: history, minutes: minutes, select: openAccount)
                                    .padding(.top, 12)
                            }
                        }.font(.system(size: 13, weight: .medium))
                    } else if let data, let snapshot {
                        if let recent, recent.0 == key,
                           (-60..<120).contains(now.timeIntervalSince(recent.1.at)) || example {
                            RecentWorkView(work: recent.1, rows: rows, money: money, select: select)
                        }
                        summary(snapshot, detailKey: detailKey)
                        if interval == nil { projects(data, key: key, detailKey: detailKey) }
                        SubscriptionReviewView(rows: rows, book: book, history: history, now: now, generated: generated, example: example,
                                               allowScenario: groupsAvailable && !filtered, select: select)
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
                    }
                }.padding(18)
            }.id(planning)
        }
        .onAppear { if PreferencesStore.shared.displayCurrency == .krw && !example { rates.refreshIfNeeded() } }
        .onChange(of: key) { _ in interval = nil; showSessions = false; sessionSnapshot = nil }
        .onChange(of: planning) { _ in
            interval = nil
            showReplay = false
            showSessions = false
        }
        .onChange(of: interval) { _ in showSessions = false; sessionSnapshot = nil }
        .onChange(of: showSessions) { if !$0 { sessionSnapshot = nil } }
        .task(id: readRecent ? key : nil) {
            guard readRecent, key.members.values.contains(where: { OrcaPreflight.services.contains($0) }) else { return }
            if key.example {
                recent = (key, RecentWork.example(now: now, members: key.members))
                return
            }
            let root = CredentialStore.appSupportURL.deletingLastPathComponent().appendingPathComponent("DashIsland")
            while !Task.isCancelled {
                let task = Task.detached(priority: .utility) {
                    await DashboardActivity.recentWork(accounts: key.accounts, root: root, now: Date())
                }
                let work = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled else { return }
                recent = work.map { (key, $0) }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .task(id: enrich ? detailKey : nil) {
            guard enrich, let data, sessionSnapshot?.0 != detailKey else { return }
            let date = detailKey.interval != nil || key.example ? data.at : Date()
            if key.example {
                sessionSnapshot = (detailKey, data, SessionUsage.example(data, members: key.members, interval: detailKey.interval))
                return
            }
            let root = CredentialStore.appSupportURL.deletingLastPathComponent().appendingPathComponent("DashIsland")
            let task = Task.detached(priority: .utility) {
                await DashboardActivity.loadDetail(accounts: key.accounts, root: root, now: date, range: key.range,
                                                   includeSessions: true, interval: detailKey.interval)
            }
            let (records, report) = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled, let report else { return }
            let detail = GroupActivity(members: key.members, readings: records, at: date, range: key.range)
            sessionSnapshot = (detailKey, detail, report)
            // Keep the time axis pinned. Delayed records must update both
            // the chart and its project breakdown at the same cutoff.
            if let index = detailKey.interval, !detail.combined.bins[index].hasData { return }
            if detailKey.interval != nil || result?.0 != key || (result?.1.data.at ?? .distantPast) < date {
                result = (key, ActivityInsights(detail))
            }
        }
        .task(id: read ? key : nil) {
            guard read else { return }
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
                let data = GroupActivity(members: key.members, readings: records, at: date, range: key.range)
                if result?.0 != key || (result?.1.data.at ?? .distantPast) <= date {
                    result = (key, ActivityInsights(data))
                }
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
                    if let data, !planning {
                        Text("Accounts with calls")
                        Text("\(data.reporting)/\(rows.count)").monospacedDigit()
                    }
                }.font(.caption).foregroundStyle(DeskColor.muted).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            if planning {
                Picker("Task length", selection: $minutes) {
                    ForEach(WorkForecast.durations, id: \.self) { Text("\($0) min").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 202)
            } else { ChartRangePicker(range: $range) }
        }
    }

    @ViewBuilder private func projects(_ data: GroupActivity, key: Request, detailKey: LoadKey) -> some View {
        if data.combined.total.hasData &&
            key.members.values.contains(where: { $0 == "codex" || $0 == "claude" }) {
            DisclosureGroup(interval == nil ? "Projects and sessions" : "Projects in selected interval", isExpanded: $showSessions) {
                if showSessions {
                    if let snapshot = sessionSnapshot, snapshot.0 == detailKey {
                        if let index = interval, !snapshot.1.combined.bins[index].hasData {
                            HStack {
                                Text("Interval unavailable").foregroundStyle(IslandColor.warning)
                                Button("Refresh sessions") { sessionRevision += 1 }
                            }.padding(.top, 10)
                        } else {
                            SessionUsageView(report: snapshot.2, data: snapshot.1, rows: rows, money: money,
                                             example: example, interval: interval) {
                                sessionRevision += 1
                            }.id(sessionRevision).padding(.top, 10)
                        }
                    } else {
                        ProgressView("Matching local sessions").controlSize(.small).padding()
                    }
                }
            }.font(.system(size: 13, weight: .medium))
        }
    }

    @ViewBuilder private func summary(_ snapshot: ActivityInsights, detailKey: LoadKey) -> some View {
        let data = snapshot.data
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
            } else {
                UsageExplorer(snapshot: snapshot, rows: rows, example: example, money: money, interval: $interval, open: { key in
                    guard let row = rows.first(where: { $0.dashboardID == key }) else { return }
                    if let interval, let activity = data.accounts[key] {
                        jump = ActivityJump(member: key, login: accounts[key], range: range, example: example,
                                            money: money, index: interval, at: data.at, activity: activity)
                    }
                    select(row.id)
                }) {
                    projects(data, key: detailKey.request, detailKey: detailKey)
                }.id(range.rawValue)
            }
            if data.partial {
                Label("Partial total. Check account details.", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(IslandColor.warning)
            }
        }.padding(16).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 16))
        if total.hasData {
            DisclosureGroup("By service", isExpanded: $showServices) {
                if showServices {
                    serviceBreakdown(services, data: data, total: total).padding(.top, 10)
                    Text("Captured calls for current members only. Quotas are shown separately by account.")
                        .font(.caption).foregroundStyle(DeskColor.muted).padding(.top, 6)
                }
            }.font(.system(size: 13, weight: .medium)).padding(.horizontal, 4)
        }
    }

    private func serviceBreakdown(_ services: [String], data: GroupActivity, total: DashboardActivity.Bin) -> some View {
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
                    if !planning && !loading && activity?.notice == nil && activity?.total.hasData != true {
                        let empty: LocalizedStringKey = activity == nil ? "Waiting for verified account activity" : "No captured calls in this period"
                        Text(activity == nil ? "Unverified" : "No calls recorded").font(.caption2).lineLimit(1).foregroundStyle(DeskColor.muted)
                            .help(Text(empty)).accessibilityLabel(Text(empty))
                    }
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(DeskColor.muted)
                }
                if planning {
                    HStack(spacing: 6) {
                        Text(book.folderName(row)).lineLimit(1)
                        Spacer()
                        if row.uniqueLogin == false {
                            Image(systemName: "person.2").foregroundStyle(IslandColor.warning)
                                .help("Duplicate login. Check account settings.")
                        } else if windows.count == 1, let w = windows.first,
                           row.current(at: now, generated: generated), w.cached != true, w.blocked != true,
                           (w.resetAt ?? .distantPast) > now {
                            Text(WorkForecast.windowName(label)).lineLimit(1)
                            Text("\(w.usedPercent)% used").monospacedDigit()
                        } else { Image(systemName: "clock").help("Previous reading") }
                    }.font(.caption).foregroundStyle(DeskColor.muted)
                } else if windows.count == 1, let w = windows.first {
                    HStack(spacing: 8) {
                        let fresh = row.current(at: now, generated: generated) && w.cached != true && w.blocked != true && (w.resetAt ?? .distantPast) > now
                        Text(WorkForecast.windowName(label)).lineLimit(1).foregroundStyle(DeskColor.muted)
                        Text("\(w.usedPercent)%").foregroundStyle(fresh ? .white : DeskColor.muted)
                        if !fresh { Image(systemName: "clock").help("Previous reading") }
                        quotaLine(row, w).frame(height: 22)
                    }.font(.caption).monospacedDigit()
                }
                if !planning, let bin = activity?.total, bin.hasData {
                    HStack {
                        Text(ActivityFormat.tokens(bin.tokens) + " " + String(localized: "Tokens"))
                        Spacer()
                        Text(ActivityFormat.cost(bin))
                        if bin.unpriced { Image(systemName: "exclamationmark.circle").foregroundStyle(IslandColor.warning) }
                    }.font(.system(size: 12, weight: .medium)).monospacedDigit()
                }
                if !planning, let notice = activity?.notice {
                    Text(notice).font(.caption).foregroundStyle(IslandColor.warning)
                }
            }.padding(.vertical, 11).overlay(alignment: .bottom) { Rectangle().fill(DeskColor.rule).frame(height: 1) }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func quotaLine(_ row: Row, _ window: StatusExport.Window) -> some View {
        let id = row.dashboardID, label = window.label
        let color = VendorLogoView.markTint(for: row.vendor)
        let plot = DashboardHistory(example ? DashboardHistory.example(window, now: now) : history[id]?.samples[label] ?? [],
                                    live: example ? DashboardTrend.example(window, now: now) : session.readings[id]?[label] ?? [],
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

/// Only the resident app has live evidence. Revalidate a backup at click time.
private struct InterruptionWarning: View {
    let rows: [StatusExport.Account]
    let now: Date
    let select: (String, Bool) -> Void
    @ObservedObject private var guardCenter = OrcaGuardCenter.shared

    var body: some View {
        let members = Set(rows.map(\.dashboardID))
        if let risk = guardCenter.risks.first(where: {
            $0.expires > now && members.contains($0.vendor + "/" + $0.id.short)
        }) {
            let backup = risk.backup.flatMap { b in
                b.expires > now && members.contains(risk.vendor + "/" + b.id.short) ? b : nil
            }
            Button {
                let current = guardCenter.currentRisk(risk.id)
                let destination = current?.backup?.id == backup?.id ? current?.destination(at: Date()) : nil
                let id = destination ?? risk.id
                select(id.short, id != risk.id)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "clock.badge.exclamationmark").font(.title2).foregroundStyle(IslandColor.warning)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(risk.label + "  " + risk.message(now: now)).font(.system(size: 13, weight: .semibold))
                        if let backup { Text("20 min backup: \(backup.label)") }
                        else if risk.preparing { Text("Save a checkpoint before the next long task.") }
                        else { Text("Next reset \(UsagePace.clock(risk.reset, now: now))") }
                    }.font(.caption).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }.padding(13).foregroundStyle(.white).background(IslandColor.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
            }.buttonStyle(.plain)
        }
    }
}
