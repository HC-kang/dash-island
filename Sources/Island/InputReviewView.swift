import SwiftUI
import UniformTypeIdentifiers

/// Keep evidence next to the session. Raw token totals include cache reads.
/// Price coverage must be complete on both sides to show a cost change.
struct InputEvidenceView: View {
    let finding: InputReview.Finding
    var live = false
    @Environment(\.islandTheme) private var theme
    @State private var expanded = false

    private func change(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0...1)).sign(strategy: .always()))
    }

    var body: some View {
        let volume = finding.window.large
        let color = theme.accent.ink
        VStack(alignment: .leading, spacing: 9) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.stack").foregroundStyle(color)
                    Text("\(volume.records) large inputs").fontWeight(.semibold)
                    if !live || finding.next != nil {
                        Text(finding.end.addingTimeInterval(-900), format: .dateTime.month().day().hour().minute())
                            .foregroundStyle(DeskColor.muted)
                    }
                    Spacer(minLength: 2)
                    if let change = finding.tokenChange {
                        Text("Tokens per call \(self.change(change))").foregroundStyle(color)
                    } else {
                        Text("\(ActivityFormat.tokens(finding.input)) input tokens").foregroundStyle(DeskColor.muted)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(color)
                }.frame(minHeight: 20).contentShape(Rectangle()).lineLimit(1).minimumScaleFactor(0.75)
            }.buttonStyle(.plain)
            if expanded {
                Text(finding.id.model).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 10) {
                    Text("New input \(ActivityFormat.tokens(finding.input - finding.cached))")
                    Text("Cache reads \(ActivityFormat.tokens(finding.cached))")
                    Spacer(minLength: 0)
                    if !volume.amount.unpriced {
                        Text("API estimate \(ActivityFormat.cost(volume.amount))")
                    }
                }.lineLimit(1).minimumScaleFactor(0.75)
                if let next = finding.next {
                    Divider()
                    Text("All calls on the same model, following 15 min vs flagged 15 min").foregroundStyle(DeskColor.muted)
                    comparison("Calls", String(finding.window.all.records), String(next.all.records), nil)
                    comparison("Tokens per call", ActivityFormat.tokens(Int64(finding.window.perCall)),
                               ActivityFormat.tokens(Int64(next.perCall)), finding.tokenChange)
                    if let delta = finding.costChange {
                        comparison("API estimate per call", cost(finding.window), cost(next), delta)
                    } else {
                        Text("No comparable price for both windows.").foregroundStyle(DeskColor.muted)
                    }
                    comparison("Total tokens", ActivityFormat.tokens(finding.window.all.amount.tokens),
                               ActivityFormat.tokens(next.all.amount.tokens), nil)
                }
                Text("Input review guidance").foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.font(.system(size: 11)).monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, expanded ? 11 : 5)
            .background(color.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
    }

    private func cost(_ window: InputReview.Window) -> String {
        guard let usd = window.unitCost else { return "—" }
        return usd.formatted(.currency(code: "USD").precision(.fractionLength(2...5)))
    }

    private func comparison(_ name: LocalizedStringKey, _ a: String, _ b: String, _ delta: Double?) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(DeskColor.muted)
            Spacer(minLength: 0)
            Text(a)
            Image(systemName: "arrow.right").foregroundStyle(DeskColor.muted)
            Text(b).fontWeight(.semibold)
            if let delta { Text(change(delta)).foregroundStyle(theme.accent.ink) }
        }.lineLimit(1).minimumScaleFactor(0.75)
    }
}

struct InputReviewList: View {
    let report: SessionUsage
    let rows: [StatusExport.Account]
    let example, partial: Bool
    @State private var failed = false
    @State private var expanded = false
    @State private var limit = 5
    @Environment(\.islandTheme) private var theme

    private func export() {
        guard let window = UsageOverviewWindow.shared.window else { return }
        failed = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = example ? "Example-Comparisons.csv" : "Dash-Island-Comparisons.csv"
        panel.message = String(localized: "Comparison CSV privacy")
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try report.inputs.csv(projects: report.projects(money: false), example: example,
                                      partial: partial).write(to: url, options: .atomic)
            } catch { failed = true }
        }
    }

    var body: some View {
        let findings = report.inputs.findings
        if report.inputs.limited {
            Text("Too many streams to check. Select a shorter period.").foregroundStyle(DeskColor.muted)
        } else if !findings.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                if expanded {
                    let names = Dictionary(uniqueKeysWithValues: report.projects(money: false).map { ($0.id, $0.name) })
                    VStack(alignment: .leading, spacing: 12) {
                        let prices = findings.compactMap(\.costChange)
                        let tokens = findings.compactMap(\.tokenChange)
                        if !tokens.isEmpty {
                            HStack {
                                decreases("Fewer tokens per call", tokens)
                                Spacer()
                                decreases("Lower API estimate per call", prices)
                            }.padding(.vertical, 4)
                        }
                        Text("Input review criteria").foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
                        Button(action: export) {
                            Label("Save comparisons", systemImage: "square.and.arrow.up")
                        }.buttonStyle(.plain).foregroundStyle(theme.accent.ink)
                        if failed { Text("Unable to save project usage.").foregroundStyle(IslandColor.warning) }
                        ForEach(findings.prefix(limit)) { finding in
                            let key = finding.id.session
                            if let row = rows.first(where: { $0.dashboardID == key.member }) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        VendorLogoView(vendorID: row.vendor, size: 14)
                                        Text(names[key.ref.directory] ?? key.ref.project).fontWeight(.semibold)
                                        Text(row.label).foregroundStyle(DeskColor.muted)
                                        Spacer(minLength: 0)
                                        if !example, let session = key.ref.providerSession {
                                            OrcaFocusButton(provider: row.vendor, session: session)
                                        }
                                    }.lineLimit(1).truncationMode(.middle)
                                    InputEvidenceView(finding: finding)
                                }
                            }
                        }
                        if limit < findings.count {
                            Button("Show more intervals") { limit += 10 }.buttonStyle(.plain).foregroundStyle(theme.accent.ink)
                        }
                    }.padding(.top, 10)
                }
            } label: {
                HStack {
                    Text("Repeated large inputs").fontWeight(.semibold)
                    Spacer()
                    Text("\(findings.count) windows").foregroundStyle(theme.accent.ink)
                }
            }
        }
    }

    private func decreases(_ name: LocalizedStringKey, _ values: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.caption).foregroundStyle(DeskColor.muted)
            if values.isEmpty { Text("—") }
            else {
                Text("\(values.filter { $0 < 0 }.count) of \(values.count) windows")
                    .font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
            }
        }
    }
}
