import SwiftUI

/// The same snapshot as the chart and folder list. Expanding this row never
/// scans a file, refreshes an account or mixes live calls into a past bin.
struct SessionCoverageView: View {
    let coverage: SessionCoverage
    let compareHour: Bool
    let partial: Bool
    let money: Bool
    @Environment(\.islandTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !coverage.services.isEmpty {
                HStack {
                    Text("Calls with a session ID").fontWeight(.semibold)
                    Spacer()
                    if compareHour { heading("Last hour of range") }
                    heading("Selected period")
                }
                ForEach(coverage.services.keys.sorted(), id: \.self) { vendor in
                    if let value = coverage.services[vendor] {
                        HStack {
                            VendorLogoView(vendorID: vendor, size: 14)
                            Text(verbatim: vendor == "claude" ? "Claude" : "Codex")
                            Spacer()
                            if compareHour { ratio(value.lastHourDirect, value.lastHour) }
                            ratio(value.direct, value.total)
                        }
                    }
                }
                Text("Session source note").font(.caption).foregroundStyle(DeskColor.muted)
                if partial { Text("Partial session figures").foregroundStyle(IslandColor.warning) }
            }
            if coverage.recovered.hasData {
                line("Linked by request ID", coverage.recovered).foregroundStyle(theme.accent.ink)
            }
            if !coverage.excluded.isEmpty {
                if !coverage.services.isEmpty || coverage.recovered.hasData { Divider() }
                Text("Why tokens are unlinked").fontWeight(.semibold)
                ForEach(SessionCoverage.Reason.allCases, id: \.self) { key in
                    if let bin = coverage.excluded[key] {
                        line(label(key), bin).foregroundStyle(DeskColor.muted)
                    }
                }
                if coverage.excluded[.noRequestMatch] != nil && compareHour {
                    Text("Session interval tip").font(.caption).foregroundStyle(DeskColor.muted)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12).background(Color.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.caption).foregroundStyle(DeskColor.muted)
            .frame(width: 104, alignment: .trailing)
    }

    private func ratio(_ value: Int, _ total: Int) -> some View {
        Group {
            if total > 0 {
                HStack(spacing: 3) {
                    Text(value.formatted()).fontWeight(.semibold)
                    Text(verbatim: "/ " + total.formatted()).foregroundStyle(DeskColor.muted)
                }
            } else {
                Text("No output calls").foregroundStyle(DeskColor.muted)
            }
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            .frame(width: 104, alignment: .trailing)
    }

    private func label(_ key: SessionCoverage.Reason) -> LocalizedStringKey {
        switch key {
        case .noRequestMatch: return "Claude request ID unmatched"
        case .noFolder: return "No unique Orca project"
        case .conflict: return "Conflicting or invalid session data"
        case .missing: return "No usable session ID"
        case .limit: return "Session list limit reached"
        case .unsupported: return "Grok and Antigravity usage"
        }
    }

    private func line(_ title: LocalizedStringKey, _ value: DashboardActivity.Bin) -> some View {
        HStack {
            Text(title)
            Spacer()
            if money {
                Text(ActivityFormat.cost(value)).monospacedDigit()
            } else {
                Text("\(ActivityFormat.tokens(value.tokens)) tokens").monospacedDigit()
            }
        }
    }
}
