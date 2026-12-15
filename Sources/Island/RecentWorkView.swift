import SwiftUI

struct OrcaFocusButton: View {
    let provider: String
    let session: UUID
    @State private var looking = false
    @State private var message: LocalizedStringKey?
    @Environment(\.islandTheme) private var theme

    var body: some View {
        Button {
            message = nil
            looking = true
        } label: {
            HStack(spacing: 5) {
                if looking { ProgressView().controlSize(.mini) }
                Text(looking ? "Finding terminal" : "Find in Orca")
                if !looking { Image(systemName: "arrow.up.right").font(.caption2) }
            }.font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.accent.ink)
                .padding(.horizontal, 10).frame(height: 25)
                .background(theme.accent.color.opacity(0.11), in: Capsule())
        }.buttonStyle(.plain).fixedSize().disabled(looking)
            .help("Show the matching open terminal without sending input")
            .task(id: looking) {
                guard looking else { return }
                defer { looking = false }
                do { try await OrcaTerminal.focus(provider: provider, session: session) }
                catch OrcaTerminal.Failure.ambiguous { message = "Multiple terminal matches" }
                catch { if !Task.isCancelled { message = "No matching terminal" } }
            }
            .popover(isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                if let message { Text(message).font(.callout).frame(width: 235).fixedSize(horizontal: false, vertical: true).padding(14) }
            }
    }
}

struct RecentWorkView: View {
    let work: RecentWork
    let rows: [StatusExport.Account]
    let money: Bool
    let select: (String) -> Void
    @Environment(\.islandTheme) private var theme
    @State private var limit = 1

    var body: some View {
        let items = work.ranked(money: money)
        let accent = theme.accent.ink
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "waveform").foregroundStyle(accent)
                Text("Recent sessions").fontWeight(.semibold)
                Text("Last 15 min").foregroundStyle(DeskColor.muted)
                Text(work.at, style: .time).foregroundStyle(DeskColor.muted).monospacedDigit()
                Spacer()
                if items.count > 1 {
                    Button {
                        limit = limit >= items.count ? 1 : min(items.count, limit + 5)
                    } label: {
                        HStack(spacing: 4) {
                            if limit >= items.count { Text("Collapse sessions") }
                            else { Text("\(items.count - limit) more sessions") }
                            Image(systemName: limit >= items.count ? "chevron.up" : "chevron.down").font(.caption2)
                        }.foregroundStyle(accent).frame(minHeight: 20)
                    }.buttonStyle(.plain)
                }
            }.font(.system(size: 12))
            ForEach(items.prefix(limit)) { item in
                if item.id != items.first?.id { Divider() }
                if let row = rows.first(where: { $0.dashboardID == item.id.member }) {
                    line(item, row: row)
                    let checks = work.report.inputs.findings.filter { $0.id.session == item.id }
                    if let finding = checks.first(where: { $0.next != nil }) ?? checks.first(where: { $0.id.offset == 0 }) {
                        InputEvidenceView(finding: finding, live: true).id(finding.id)
                    }
                }
            }
            if !work.incomplete.isEmpty || work.report.unlinked.hasData {
                Text("Only verified session matches shown").font(.caption).foregroundStyle(DeskColor.muted)
            }
        }.padding(.horizontal, 16).padding(.vertical, 13)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [theme.accent.color.opacity(0.095), DeskColor.tile],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(theme.accent.color.opacity(0.18), lineWidth: 0.8))
    }

    private func line(_ item: RecentWork.Item, row: StatusExport.Account) -> some View {
        let tint = item.surge ? IslandColor.warning : theme.accent.ink
        let entry = item.entry
        let current = money ? ActivityFormat.cost(entry.amount) : ActivityFormat.tokens(entry.amount.tokens)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 14) {
                Button { select(row.id) } label: {
                    HStack(spacing: 10) {
                        VendorLogoView(vendorID: row.vendor, size: 23)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(item.project).font(.system(size: 16, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                                Text("#" + String(item.number)).font(.caption).foregroundStyle(DeskColor.muted)
                            }
                            HStack(spacing: 5) {
                                Text(row.label).foregroundStyle(.white.opacity(0.86))
                                if let model = item.model { Text(model).foregroundStyle(DeskColor.muted) }
                            }.font(.caption).lineLimit(1).truncationMode(.middle)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("View account in dashboard")
                Spacer(minLength: 1)
                histogram(entry, tint: tint)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(current).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(money ? "API estimate" : "Tokens").font(.caption).foregroundStyle(DeskColor.muted)
                }.fixedSize()
                if let session = entry.id.ref.providerSession {
                    OrcaFocusButton(provider: row.vendor, session: session).id(entry.id)
                }
            }
            HStack(spacing: 8) {
                if let driver = item.driver, let multiple = item.multiple {
                    let ratio = String(format: "%.1f", multiple)
                    let factor = String(format: "%.1f", driver.factor)
                    Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(tint)
                    Text("\(ratio)× vs prior 15 min").fontWeight(.semibold).foregroundStyle(tint)
                    if driver.calls { Text("Calls \(factor)×") }
                    else if money { Text("Estimate per call \(factor)×") }
                    else { Text("Tokens per call \(factor)×") }
                } else {
                    Text("\(entry.calls) calls")
                    if let before = item.previous, before.amount.value(money) != nil {
                        let label = money ? ActivityFormat.cost(before.amount) : ActivityFormat.tokens(before.amount.tokens)
                        Text("Prior 15 min \(label)")
                    }
                }
                Spacer(minLength: 2)
                Text(item.active ? "Call within 3 min" : "Last captured call")
                Text(entry.last, style: .time).monospacedDigit()
            }.font(.system(size: 11)).foregroundStyle(DeskColor.muted).lineLimit(1).minimumScaleFactor(0.83)
        }
    }

    private func histogram(_ entry: SessionUsage.Entry, tint: Color) -> some View {
        let values = (0..<15).map { entry.bins[$0]?.value(money) ?? 0 }
        let peak = max(values.max() ?? 0, 0.000001)
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(values.indices, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(values[i] > 0 ? tint.opacity(0.45 + 0.55 * values[i] / peak) : DeskColor.rule)
                    .frame(width: 4, height: max(2, 30 * values[i] / peak))
            }
        }.frame(height: 30, alignment: .bottom).accessibilityHidden(true).help("Usage by minute, last 15 min")
    }
}
