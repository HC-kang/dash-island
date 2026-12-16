import SwiftUI

struct TaskAllocationView: View {
    typealias Lane = TaskAllocation.Lane
    typealias Pick = TaskAllocation.Pick
    let rows: [StatusExport.Account]
    let book: DashboardBook
    let now: Date
    let generated: Date
    let minutes: Int
    let history: [String: QuotaHistory]
    let session: DashboardSession
    let accounts: [String: Account]
    let excluded: Set<String>
    let example: Bool
    let refreshing: Bool
    let refresh: () -> Void
    @Binding var preferFable: Set<String>
    let select: (String, String) -> Void
    @Environment(\.islandTheme) private var theme
    @State private var copied: String?
    @State private var feedback: LocalizedStringKey?

    var body: some View {
        let plan = TaskAllocation(rows: rows, book: book, now: now, generated: generated, minutes: minutes,
                                  history: history, matched: Set(accounts.keys), session: session, excluded: excluded, preferFable: preferFable, example: example)
        let end = now.addingTimeInterval(Double(minutes * 60))
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(UsagePace.clock(now, now: now) + " → " + UsagePace.clock(end, now: now))
                    .font(.system(size: 15, weight: .medium, design: .rounded)).monospacedDigit().foregroundStyle(.white)
                Spacer()
                Text("One task per account").font(.callout)
            }
            if let feedback {
                Text(feedback).font(.callout).foregroundStyle(theme.accent.ink)
            }
            ForEach(plan.sections) { section in
                sectionView(section)
            }
        }.font(.caption).foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            copied = nil
            feedback = nil
        }
    }

    private func sectionView(_ section: TaskAllocation.Section) -> some View {
        let folder = book.folders.first { $0.id == section.folder }
        let count = section.supported
        let pending = section.lanes.filter { $0.hold == .refresh }
        let visible = section.displayLanes
        let tint = book.accent(section.folder)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: book.icon(section.folder)).foregroundStyle(tint)
                Text(folder?.name ?? String(localized: "Unassigned")).fontWeight(.semibold).lineLimit(1)
                Spacer()
                if count > 0 {
                    Text("\(count) suggested").foregroundStyle(theme.accent.ink).fontWeight(.medium)
                } else { Text("No supported picks yet").foregroundStyle(DeskColor.muted) }
            }.padding(.vertical, 11).padding(.horizontal, 15).background(tint.opacity(0.065))
            ForEach(visible) { lane in
                if lane.id != visible.first?.id { Divider().padding(.leading, 15) }
                HStack(spacing: 10) {
                    VendorLogoView(vendorID: lane.vendor, size: 18)
                        .foregroundStyle(VendorLogoView.markTint(for: lane.vendor))
                        .frame(width: 32, height: 32)
                        .background(VendorLogoView.markTint(for: lane.vendor).opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    Text(lane.fable ? "Fable" : UsageOverview.name(lane.vendor))
                        .font(.system(size: 12, weight: .medium)).frame(width: 75, alignment: .leading)
                    if let pick = lane.pick, pick.evidence == .limits {
                        Button { select(pick.row.id, pick.window.label) } label: {
                            HStack {
                                Text(pick.row.label).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text("Too little history to suggest").font(.callout)
                                Image(systemName: "chevron.right").font(.caption2)
                            }.foregroundStyle(DeskColor.muted).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("View account in dashboard")
                    } else if let pick = lane.pick {
                        account(pick)
                        if !example, accounts[pick.row.dashboardID] != nil { copyButton(pick) }
                    } else if let hold = lane.hold {
                        VStack(alignment: .leading, spacing: 5) {
                            reason(hold).foregroundStyle(holdTint(hold)).font(.callout)
                            if let item = lane.expiry, let expiry = item.pass.expiry {
                                Button { select(item.row.id, lane.fable ? "Fable" : "") } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "ticket")
                                        Text(item.row.label).lineLimit(1).truncationMode(.middle)
                                        Text(item.pass.scope.title)
                                        Text("\(item.pass.count) passes expire \(UsagePace.clock(expiry, now: now))")
                                    }.font(.caption).foregroundStyle(IslandColor.warning).lineLimit(1).minimumScaleFactor(0.8)
                                }.buttonStyle(.plain).help("View account in dashboard")
                            }
                        }
                        Spacer(minLength: 0)
                        if hold == .shared {
                            Button {
                                if lane.fable { preferFable.insert(section.id) }
                                else { preferFable.remove(section.id) }
                            } label: {
                                Text(lane.fable ? "Prioritize Fable" : "Prioritize general tasks")
                                    .fontWeight(.medium).foregroundStyle(theme.accent.ink)
                                    .padding(.horizontal, 10).frame(height: 26)
                                    .background(theme.accent.color.opacity(0.09), in: Capsule())
                            }.buttonStyle(.plain).fixedSize()
                        }
                    }
                }.padding(.horizontal, 15).padding(.vertical, 12)
            }
            if !pending.isEmpty {
                if !visible.isEmpty { Divider().padding(.leading, 15) }
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                    Text(pending.map { $0.fable ? "Fable" : UsageOverview.name($0.vendor) }.joined(separator: ", "))
                        .lineLimit(2).minimumScaleFactor(0.85)
                    Spacer(minLength: 5)
                    Button(action: refresh) {
                        Label("Refresh limits", systemImage: "arrow.clockwise")
                            .frame(height: 24).padding(.horizontal, 9)
                            .background(DeskColor.tile, in: Capsule())
                    }.buttonStyle(.plain).disabled(example || refreshing).fixedSize()
                }.foregroundStyle(DeskColor.muted).font(.callout).padding(.horizontal, 15).padding(.vertical, 10)
            }
        }.font(.system(size: 13)).foregroundStyle(.white)
            .background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func account(_ pick: Pick) -> some View {
        let row = pick.row
        let accent = theme.accent.ink
        return Button { select(row.id, pick.window.label) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(row.label).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(row.label)
                    if pick.active {
                        Image(systemName: "waveform").foregroundStyle(IslandColor.warning).help("Recent local activity")
                    }
                    if let tier = book.tier(row) {
                        Text(tier).foregroundStyle(DeskColor.muted).font(.caption).lineLimit(1).layoutPriority(-1)
                    }
                    Spacer(minLength: 2)
                    if let margin = pick.margin {
                        (margin.conditional
                            ? Text("\(margin.remaining)% left if limits match")
                            : Text("Replay / \(margin.remaining)% left"))
                            .foregroundStyle(accent).fontWeight(.semibold)
                    } else if let until = pick.until {
                        Text("Pace until \(UsagePace.clock(until, now: now))").foregroundStyle(accent)
                    }
                }.lineLimit(1).minimumScaleFactor(0.78)
                let w = pick.margin?.window ?? pick.window
                HStack(spacing: 5) {
                    Text(WorkForecast.windowName(w.label)).lineLimit(1).truncationMode(.middle)
                    Text("\(w.usedPercent)% used")
                    if let m = pick.margin { Text("Peak +\(m.peak.points) pp") }
                    Spacer(minLength: 1)
                    Text("Next reset \(UsagePace.clock(pick.reset, now: now))")
                }.font(.caption).foregroundStyle(DeskColor.muted).lineLimit(1).minimumScaleFactor(0.78)
                if let hint = pick.opportunity {
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("\(WorkForecast.windowName(hint.label))  \(hint.remaining)% left")
                        Spacer(minLength: 2)
                        Text("Start by \(UsagePace.clock(hint.startBy, now: now)) at this pace")
                    }.font(.system(size: 11, weight: .medium)).foregroundStyle(accent)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .help(hint.repeated ? "At least 30% remained before both previous weekly resets." :
                                "Based on the current readings. Recheck before starting later.")
                }
                if let pass = ResetOpportunity.expiringPass(row, book: book, labels: [pick.window.label],
                                                           now: now, reset: pick.reset), let expiry = pass.expiry {
                    HStack(spacing: 5) {
                        Image(systemName: "ticket")
                        Text(pass.scope.title)
                        Text("\(pass.count) passes expire \(UsagePace.clock(expiry, now: now))")
                    }.font(.caption).foregroundStyle(IslandColor.warning).lineLimit(1).minimumScaleFactor(0.8)
                }
                if pick.preservesFable {
                    Text("Fable limit reached. General work is still available.")
                        .font(.caption).foregroundStyle(accent)
                }
                if !example && row.vendor == "agy" {
                    Text("Antigravity changes HOME for the CLI session.").font(.caption).foregroundStyle(DeskColor.muted)
                }
            }.monospacedDigit().contentShape(Rectangle())
        }.buttonStyle(.plain).help("View account in dashboard")
    }

    private func holdTint(_ hold: TaskAllocation.Hold) -> Color {
        switch hold {
        case .risk, .reset, .full: return IslandColor.warning
        default: return DeskColor.muted
        }
    }

    private func reason(_ hold: TaskAllocation.Hold) -> Text {
        switch hold {
        case .excluded: return Text("All accounts excluded")
        case .refresh: return Text("Refresh limits to check availability.")
        case .duplicate: return Text("Duplicate login. Check account settings.")
        case .shared: return Text("No separate login verified for this task.")
        case .full(let at): return Text("Limit reached. Recheck at \(UsagePace.clock(at, now: now))")
        case .reset(let at): return Text("Reset during task. Recheck at \(UsagePace.clock(at, now: now))")
        case .risk(.some(let at)): return Text("May run out at \(UsagePace.clock(at, now: now))")
        case .risk(nil): return Text("The busiest recorded stretch would exhaust the limit.")
        }
    }

    private func copyButton(_ pick: Pick) -> some View {
        let key = pick.row.dashboardID
        return Button {
            let root = CredentialStore.appSupportURL.deletingLastPathComponent().appendingPathComponent("DashIsland")
            let launcher = root.appendingPathComponent("tracking/account-cli")
            copied = key + UUID().uuidString
            let store = DashboardStore.shared
            store.reload()
            guard !example, !store.readError, store.book == book,
                  let account = accounts[key], account.id.short == pick.row.id,
                  account.vendorID == pick.row.vendor,
                  let latest = DashboardReadings.load(root: root, verifying: key),
                  latest.accounts[key] == account,
                  let row = latest.report.accounts.first(where: { $0.dashboardID == key }),
                  row.current(at: Date(), generated: latest.report.generatedAt),
                  row.windows == pick.row.windows, row.plan == pick.row.plan,
                  row.uniqueLogin == pick.row.uniqueLogin,
                  row.missingPair == nil,
                  pick.valid(at: Date(), generated: generated, minutes: minutes) else {
                feedback = "Refresh limits to check availability."
                return
            }
            guard launcher.resolvingSymlinksInPath().path == launcher.path,
                  FileManager.default.isExecutableFile(atPath: launcher.path) else {
                feedback = "Connect CLI tracking to use account commands."
                return
            }
            let board = NSPasteboard.general
            board.clearContents()
            let command = #""$HOME/Library/Application Support/DashIsland/tracking/account-cli" "# + account.id.uuidString
            feedback = board.setString(command, forType: .string) ? "Account command copied. Select the model in the terminal." : "Could not copy the command."
        } label: {
            Image(systemName: "terminal").font(.system(size: 13, weight: .medium))
                .foregroundStyle(DeskColor.muted).frame(width: 29, height: 29)
                .background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).help("Copy command for this account").accessibilityLabel("Copy command for this account")
    }
}
