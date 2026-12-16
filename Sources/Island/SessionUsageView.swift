import SwiftUI
import UniformTypeIdentifiers

struct SessionUsageView: View {
    let report: SessionUsage
    let data: GroupActivity
    let rows: [StatusExport.Account]
    let money: Bool
    let example: Bool
    let interval: Int?
    let reload: () -> Void
    @State private var showCoverage = false
    @State private var saveFailed = false
    @Environment(\.islandTheme) private var theme
    @State private var open: Int?
    @State private var limit = 5
    @State private var sessionLimit = 5

    var body: some View {
        let projects = report.projects(money: money)
        let total = report.linked.tokens + report.unlinked.tokens
        let ratio = total > 0 ? Double(report.linked.tokens) / Double(total) : 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                let stamp = data.at.formatted(.dateTime.month().day().hour().minute())
                if interval == nil { Text("Session snapshot at \(stamp)").foregroundStyle(DeskColor.muted) }
                Spacer()
                if !projects.isEmpty {
                    Button(action: export) {
                        Label("Export project CSV", systemImage: "square.and.arrow.up")
                            .padding(.horizontal, 9).frame(height: 24).background(DeskColor.rule, in: Capsule())
                    }.buttonStyle(.plain).help("Project CSV privacy")
                }
                Button(action: reload) {
                    Label("Refresh sessions", systemImage: "arrow.clockwise")
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(DeskColor.rule, in: Capsule())
                }.buttonStyle(.plain)
            }.font(.caption)
            if saveFailed { Text("Unable to save project usage.").foregroundStyle(IslandColor.warning) }
            HStack {
                Label("Linked to Orca", systemImage: "link").foregroundStyle(theme.accent.ink)
                if let share = SessionCoverage.tokenShare(linked: report.linked.tokens, unlinked: report.unlinked.tokens) {
                    Text(verbatim: share).monospacedDigit()
                }
                Spacer()
                amounts(report.linked)
            }.font(.system(size: 13, weight: .semibold))
            GeometryReader { geo in
                Capsule().fill(DeskColor.rule)
                Capsule().fill(theme.accent.ink).frame(width: geo.size.width * min(1, max(0, ratio)))
            }.frame(height: 4).accessibilityHidden(true)
            if report.unlinked.hasData || !report.coverage.services.isEmpty {
                DisclosureGroup(isExpanded: $showCoverage) {
                    if showCoverage {
                        SessionCoverageView(coverage: report.coverage, compareHour: interval == nil && data.range != .hour,
                                            partial: data.partial, money: money).padding(.top, 10)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text("Session matching details")
                        Spacer(minLength: 0)
                        if report.unlinked.hasData {
                            Text("Unlinked").font(.caption)
                            amounts(report.unlinked)
                        }
                    }.foregroundStyle(DeskColor.muted)
                }
            }
            if !report.available {
                Text("Orca index unavailable").foregroundStyle(IslandColor.warning)
            } else if projects.isEmpty {
                Text("No sessions matched").foregroundStyle(DeskColor.muted)
            }
            Text("Session coverage note").font(.caption).foregroundStyle(DeskColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            InputReviewList(report: report, rows: rows, example: example, partial: data.partial || report.unlinked.hasData)
            ForEach(projects.prefix(limit)) { project in
                Divider()
                Button {
                    open = open == project.id ? nil : project.id
                    sessionLimit = 5
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: open == project.id ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold)).frame(width: 10)
                        Image(systemName: "folder").foregroundStyle(theme.accent.ink)
                        Text(project.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(project.name)
                        Spacer(minLength: 4)
                        amounts(project.total)
                    }.frame(minHeight: 24).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if open == project.id {
                    ForEach(project.sessions.prefix(sessionLimit)) { entry in
                        session(entry, number: project.numbers[entry.id] ?? 0)
                    }
                    if sessionLimit < project.sessions.count {
                        Button("More sessions") { sessionLimit += 10 }.buttonStyle(.plain).foregroundStyle(theme.accent.ink)
                    }
                }
            }
            if limit < projects.count {
                Button("More projects") { limit += 10 }.buttonStyle(.plain).foregroundStyle(theme.accent.ink)
            }
        }.font(.system(size: 12)).foregroundStyle(.white)
            .padding(16).background(DeskColor.tile, in: RoundedRectangle(cornerRadius: 16))
    }

    private func export() {
        guard let window = UsageOverviewWindow.shared.window else { return }
        saveFailed = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = example ? "Example-Projects.csv" : "Dash-Island-Projects.csv"
        panel.message = String(localized: "Project CSV privacy")
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do { try report.csv(data: data, example: example, interval: interval).write(to: url, options: .atomic) }
            catch { saveFailed = true }
        }
    }

    private func amounts(_ bin: DashboardActivity.Bin) -> some View {
        HStack(spacing: 12) {
            Text("\(ActivityFormat.tokens(bin.tokens)) tokens").foregroundStyle(money ? DeskColor.muted : Color.white)
            Text(ActivityFormat.cost(bin)).foregroundStyle(money ? Color.white : DeskColor.muted)
        }.monospacedDigit().lineLimit(1).fixedSize()
    }

    private func session(_ entry: SessionUsage.Entry, number: Int) -> some View {
        let row = rows.first { $0.dashboardID == entry.id.member }
        let models = entry.models.keys.sorted { (entry.models[$0]?.tokens ?? 0) > (entry.models[$1]?.tokens ?? 0) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("#" + String(number)).foregroundStyle(DeskColor.muted).monospacedDigit()
                if let row {
                    VendorLogoView(vendorID: row.vendor, size: 14)
                    Text(row.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                }
                Text(entry.last, format: .dateTime.month().day().hour().minute())
                    .font(.caption).foregroundStyle(DeskColor.muted).help("Last captured call")
                Spacer(minLength: 4)
                amounts(entry.amount)
                if let row, let session = entry.id.ref.providerSession {
                    OrcaFocusButton(provider: row.vendor, session: session).id(entry.id)
                }
            }.lineLimit(1).minimumScaleFactor(0.8)
            ForEach(models, id: \.self) { name in
                if let bin = entry.models[name] {
                    let share = Double(bin.tokens) / Double(max(1, entry.amount.tokens))
                    HStack(spacing: 8) {
                        Text(name.isEmpty ? String(localized: "Other models") : name)
                            .lineLimit(1).truncationMode(.middle).help(name)
                        Spacer(minLength: 6)
                        GeometryReader { geo in
                            Capsule().fill(DeskColor.rule)
                            Capsule().fill(theme.accent.ink).frame(width: geo.size.width * share)
                        }.frame(width: 64, height: 4).accessibilityHidden(true)
                        Text(share, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                        Text(ActivityFormat.cost(bin)).monospacedDigit().frame(minWidth: 64, alignment: .trailing)
                    }.font(.caption).foregroundStyle(DeskColor.muted)
                }
            }
            if data.accounts[entry.id.member]?.notice == nil, let i = entry.spike(money: money, missing: report.missing[entry.id.member] ?? []) {
                let start = data.at.addingTimeInterval(-data.range.seconds * Double(data.range.bins - i) / Double(data.range.bins))
                let stamp = start.formatted(.dateTime.month().day().hour().minute())
                Label(money ? "API estimate doubled from \(stamp)" : "Tokens doubled from \(stamp)", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.caption).foregroundStyle(IslandColor.warning)
            }
        }.padding(12).background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }
}
