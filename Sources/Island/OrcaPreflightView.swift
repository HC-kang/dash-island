import SwiftUI

/// Detailed activity counts are read only when the user opens or refreshes the sheet.
struct OrcaPreflightView: View {
    @Binding var minutes: Int
    @State var session: DashboardSession
    let close: ((row: StatusExport.Account, period: String)?) -> Void
    @Environment(\.islandTheme) private var theme
    @ObservedObject private var work = OrcaGuardCenter.shared
    @State private var snapshot: OrcaPreflight?
    @State private var book = DashboardBook()
    @State private var loading = true
    @State private var failed: LocalizedStringKey?
    @State private var revision = 0
    @State private var fable = false
    @State private var contentHeight: CGFloat = 400

    #if ISLAND_COMPARE
    var fixture: (OrcaPreflight, [ActiveQuotaRisk])?
    #endif
    private var warnings: [ActiveQuotaRisk] {
        #if ISLAND_COMPARE
        if let fixture { return fixture.1 }
        #endif
        return work.risks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Orca preflight").font(.system(size: 21, weight: .bold))
                    Text("New tasks only. Running sessions may use other accounts.")
                        .font(.system(size: 12)).foregroundStyle(DeskColor.muted)
                }
                Spacer()
                Button { revision += 1 } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
                }.disabled(loading).help("Check Orca again").accessibilityLabel("Check Orca again")
                Button { close(nil) } label: {
                    Image(systemName: "xmark").frame(width: 26, height: 26)
                }.keyboardShortcut(.cancelAction).accessibilityLabel("Close")
            }.buttonStyle(.plain)
            HStack(spacing: 12) {
                Text("Task length").fontWeight(.medium)
                Picker("Task length", selection: $minutes) {
                    ForEach(WorkForecast.durations, id: \.self) { Text("\($0) min").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 207)
                Spacer()
                Toggle("Claude Fable", isOn: $fable).toggleStyle(.switch).controlSize(.small)
            }
            if !warnings.isEmpty {
                activeWarning
            }
            if loading {
                ProgressView("Checking local accounts…").controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 204)
            } else if let failed {
                VStack(spacing: 16) {
                    Text(failed).foregroundStyle(DeskColor.muted)
                    Button("Check Orca again") { revision += 1 }
                }.frame(maxWidth: .infinity, minHeight: 204)
            } else if let snapshot {
                ScrollView(.vertical, showsIndicators: false) {
                    TimelineView(.periodic(from: snapshot.checked, by: 10)) { tick in
                        let now = max(tick.date, snapshot.checked)
                        VStack(spacing: 10) {
                            if now.timeIntervalSince(snapshot.checked) > WorkForecast.maxAge {
                                Button("Selection expired. Check Orca again.") { revision += 1 }
                                    .frame(maxWidth: .infinity, minHeight: 204)
                            } else {
                                ForEach(OrcaPreflight.services, id: \.self) { vendor in
                                    card(snapshot, vendor: vendor, now: now)
                                }
                            }
                        }
                        .background(GeometryReader { size in
                            Color.clear.onAppear { contentHeight = ceil(size.size.height) }
                                .onChange(of: size.size.height) { contentHeight = ceil($0) }
                        })
                    }
                }.frame(height: max(180, min(contentHeight, 468, (NSScreen.main?.visibleFrame.height ?? 800) - (warnings.isEmpty ? 226 : 316))))
                HStack {
                    Text("Tasks are counted across each service.")
                    Spacer()
                    Text("Orca checked \(snapshot.checked.formatted(date: .omitted, time: .shortened))")
                }.font(.system(size: 11)).foregroundStyle(DeskColor.muted)
            }
        }
        .font(.system(size: 13)).foregroundStyle(Color.white)
        .padding(23).frame(width: 548).background(theme.base.paper)
        .environment(\.colorScheme, .dark)
        #if !ISLAND_PREVIEW
        .onReceive(work.$latest) { revised in
            guard !loading else { return }
            guard var revised else {
                guard snapshot != nil else { return }
                snapshot = nil
                failed = "Selection expired. Check Orca again."
                return
            }
            if let previous = snapshot {
                guard revised.checked >= previous.checked else { return }
                if revised.checked == previous.checked { revised.activity = previous.activity }
            }
            failed = nil
            session.update(revised.readings.report, accounts: revised.readings.accounts)
            book = DashboardStore.shared.book
            snapshot = revised
        }
        #endif
        .task(id: revision) {
            #if ISLAND_COMPARE
            if let fixture {
                book = .demo(fixture.0.readings.report)
                snapshot = fixture.0
                loading = false
                return
            }
            #endif
            loading = true
            failed = nil
            snapshot = nil
            do {
                let fresh = try await OrcaAccountReader.load()
                guard !Task.isCancelled else { return }
                let groups = DashboardStore(url: CredentialStore.appSupportURL.deletingLastPathComponent()
                    .appendingPathComponent("DashIslandDashboard/groups.json"))
                guard !groups.readError else { throw OrcaAccountReader.Failure.missingData }
                book = groups.book
                session.update(fresh.readings.report, accounts: fresh.readings.accounts)
                snapshot = fresh
                #if !ISLAND_PREVIEW
                work.update(fresh, book: groups.book)
                #endif
            } catch OrcaAccountReader.Failure.missingData {
                failed = "Open Dash Island and check the account and group data."
            } catch {
                failed = "Orca is unavailable. Check that the desktop app is running."
            }
            if !Task.isCancelled { loading = false }
        }
    }

    private var activeWarning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Recent calls on this Mac", systemImage: "waveform.path.ecg").font(.caption.bold())
            ForEach(warnings.prefix(2)) { risk in
                Button {
                    close(nil)
                    #if ISLAND_COMPARE
                    let current = fixture == nil ? work.currentRisk(risk.id) : risk
                    #else
                    let current = work.currentRisk(risk.id)
                    #endif
                    let target = current?.backup?.id == risk.backup?.id ? current?.destination(at: Date()) : nil
                    UsageOverviewWindow.open(risk.route(target))
                } label: {
                    HStack {
                        VendorLogoView(vendorID: risk.vendor, size: 13)
                        Text(risk.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(risk.message(now: Date())).monospacedDigit()
                        if let backup = risk.backup {
                            Image(systemName: "arrow.right")
                            HStack(spacing: 5) {
                                Text("20 min backup").font(.caption)
                                Text(backup.label).bold().lineLimit(1).truncationMode(.middle)
                            }.foregroundStyle(theme.accent.ink)
                        } else {
                            Text("Next reset \(UsagePace.clock(risk.reset, now: Date()))")
                                .font(.caption).foregroundStyle(DeskColor.muted)
                        }
                        Image(systemName: "chevron.right").font(.caption2)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.foregroundStyle(IslandColor.warning).padding(12)
            .background(IslandColor.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func card(_ source: OrcaPreflight, vendor: String, now: Date) -> some View {
        let advice = source.advice(vendor: vendor, book: book, minutes: minutes, fable: fable,
                                   now: now, session: session, reserved: Set(warnings.compactMap { $0.backup?.id.short }))
        let entry = advice?.selected
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                VendorLogoView(vendorID: vendor, size: 16).foregroundStyle(VendorLogoView.markTint(for: vendor))
                Text(UsageOverview.name(vendor)).fontWeight(.semibold)
                if let entry {
                    Text(book.folderName(entry.row)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(DeskColor.muted)
                }
                Spacer()
                if let counts = source.activity {
                    let a = counts[vendor] ?? .init()
                    Text("\(a.working) running").foregroundStyle(DeskColor.muted)
                    if a.waiting > 0 { Text("\(a.waiting) waiting").foregroundStyle(IslandColor.warning) }
                } else { Text("Task count unavailable").foregroundStyle(DeskColor.muted) }
            }.font(.system(size: 12)).monospacedDigit()
            if let entry, let advice {
                Button { close((entry.row, advice.label)) } label: {
                    HStack(spacing: 7) {
                        Text(entry.row.label).font(.system(size: 19, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(DeskColor.muted)
                        Spacer()
                        if let window = visibleWindow(entry, now: now) {
                            Text(WorkForecast.windowName(window.label)).foregroundStyle(DeskColor.muted)
                            Text("\(window.usedPercent)% used").font(.system(size: 17, weight: .semibold, design: .rounded))
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("View account in dashboard")
                if let window = visibleWindow(entry, now: now) {
                    GeometryReader { frame in
                        Capsule().fill(.white.opacity(0.09)).overlay(alignment: .leading) {
                            Capsule().fill(VendorLogoView.markTint(for: vendor))
                                .frame(width: frame.size.width * CGFloat(window.usedPercent) / 100)
                        }
                    }.frame(height: 4).accessibilityHidden(true)
                }
                if advice.pick?.id == entry.id {
                    Label("Selected account recommended for \(minutes) min", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.accent.ink)
                } else {
                    verdict(entry, now: now).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
                if entry.state == .ready {
                    let replay = QuotaReplay.assess(entry.row, label: advice.label, minutes: minutes, now: now,
                        generated: source.readings.report.generatedAt, history: source.readings.history[entry.row.dashboardID])
                    if case .measured = replay {
                        Divider()
                        ReplayVerdict(result: replay, now: now, compact: true)
                    }
                }
                if let alternative = advice.alternative ?? advice.parallel {
                    Divider()
                    Button { close((alternative.row, advice.label)) } label: {
                        HStack {
                            Image(systemName: "arrow.triangle.branch")
                            if advice.parallel != nil {
                                Text("For a second task")
                            } else { Text("Same-group alternative for \(minutes) min") }
                            Spacer()
                            Text(alternative.row.label).bold().lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.right")
                        }.foregroundStyle(theme.accent.ink).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("View account in dashboard")
                } else if let observed = entry.row.lastSuccessAt {
                    HStack {
                        Text("Limit checked \(UsagePace.clock(observed, now: now))")
                        Spacer()
                        if let reset = visibleWindow(entry, now: now)?.resetAt {
                            Text("Resets \(UsagePace.clock(reset, now: now))")
                        }
                    }.font(.system(size: 11)).foregroundStyle(DeskColor.muted)
                }
            } else {
                Text("Could not match the selected Orca account.").fontWeight(.medium)
                Text("Check the local login and duplicate accounts.").foregroundStyle(DeskColor.muted)
            }
        }.padding(16).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 15))
    }

    private func visibleWindow(_ entry: DashboardPlan.Entry, now: Date) -> StatusExport.Window? {
        guard entry.state != .incomplete, let window = entry.window,
              window.cached != true, window.blocked != true, let reset = window.resetAt, reset > now else { return nil }
        return window
    }

    @ViewBuilder private func verdict(_ entry: DashboardPlan.Entry, now: Date) -> some View {
        if entry.state == .full {
            let names = entry.blocked.sorted().map(WorkForecast.windowName).joined(separator: ", ")
            if let deadline = entry.deadline {
                Text("\(names) full. Recheck at \(UsagePace.clock(deadline, now: now))").foregroundStyle(IslandColor.critical)
            } else { Text("\(names) limit reached").foregroundStyle(IslandColor.critical) }
        } else if entry.state == .incomplete {
            if entry.row.vendor == "claude", fable, entry.window == nil {
                Text("No Fable reading for this account.").foregroundStyle(IslandColor.warning)
            } else {
                Text("Refresh limits on the notch, then check again.").foregroundStyle(IslandColor.warning)
            }
        } else {
            switch entry.fit {
            case .interruption(let name, let out):
                Text("\(WorkForecast.windowName(name)) may run out at \(UsagePace.clock(out, now: now))")
                    .foregroundStyle(IslandColor.warning)
            case .likely:
                Text("Recent pace fits, but the recorded peak would reach the limit.").foregroundStyle(IslandColor.warning)
            case .checkReset(let date):
                Text("Recheck at \(UsagePace.clock(date, now: now))").foregroundStyle(IslandColor.warning)
            case .unknown:
                if let deadline = entry.deadline, deadline <= now.addingTimeInterval(Double(minutes * 60)) {
                    Text("Recheck at \(UsagePace.clock(deadline, now: now))").foregroundStyle(IslandColor.warning)
                } else {
                    Text("Too little recent change to predict task completion.").foregroundStyle(DeskColor.muted)
                }
            }
        }
    }
}
