import SwiftUI
import UniformTypeIdentifiers

struct PaidComparisonView: View {
    let example: Bool
    @Environment(\.islandTheme) private var theme
    @State private var bill: PaidComparison?
    @State private var problem: PaidComparison.Problem?
    @State private var busy = false
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                if let bill = example ? PaidComparison.sample : bill {
                    HStack {
                        Text(verbatim: bill.service).fontWeight(.semibold)
                        if bill.example { Label("Example data", systemImage: "flask").foregroundStyle(.orange) }
                        Spacer()
                        if !example { Button("Clear comparison") { self.bill = nil }.buttonStyle(.plain) }
                    }
                    HStack(alignment: .bottom, spacing: 16) {
                        period(bill.before, bill)
                        Image(systemName: "arrow.right").foregroundStyle(DeskColor.muted).padding(.bottom, 4)
                        period(bill.after, bill)
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(bill.change > 0 ? "Payment increase" : bill.change < 0 ? "Payment decrease" : "No change")
                                .foregroundStyle(DeskColor.muted)
                            amount(abs(bill.change), bill).foregroundStyle(bill.change < 0 ? theme.accent.ink : .primary)
                        }
                    }.lineLimit(1).minimumScaleFactor(0.78)
                    Text("Payment scope").foregroundStyle(DeskColor.muted)
                } else {
                    Text("Payment import hint").foregroundStyle(DeskColor.muted)
                }
                if let problem {
                    Label(message(problem), systemImage: "exclamationmark.circle").foregroundStyle(IslandColor.warning)
                }
                if !example {
                    HStack {
                        Button { choose() } label: {
                            Label("Select two receipts", systemImage: "doc.on.doc")
                        }.controlSize(.small).disabled(busy)
                        if busy { ProgressView().controlSize(.small) }
                        Spacer()
                        Label("Local comparison only", systemImage: "lock").foregroundStyle(DeskColor.muted)
                    }
                }
            }.padding(.top, 10).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        } label: {
            Label("Compare paid receipts", systemImage: "doc.text").font(.system(size: 13, weight: .medium))
        }
    }

    private func amount(_ minor: Int64, _ bill: PaidComparison) -> some View {
        let units = bill.currency == "USD" ? Decimal(minor) / 100 : Decimal(minor)
        return Text(verbatim: units.formatted(.currency(code: bill.currency).locale(.ui)))
            .font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
    }

    private func period(_ period: PaidComparison.Period, _ bill: PaidComparison) -> some View {
        func day(_ date: Date) -> String {
            var style = Date.FormatStyle.dateTime.month().day().locale(.ui)
            style.timeZone = PaidComparison.calendar.timeZone
            return date.formatted(style)
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: day(period.start) + " - " + day(period.end)).foregroundStyle(DeskColor.muted)
            amount(period.minor, bill)
        }
    }

    private func message(_ issue: PaidComparison.Problem) -> LocalizedStringKey {
        switch issue {
        case .files: return "Choose two readable PDF receipts of up to 5 MB and three pages each."
        case .paid: return "Check the receipt number, Amount paid and USD or KRW code."
        case .dates: return "Use two consecutive monthly periods with explicit start and end dates."
        case .product: return "Could not identify a single supported subscription."
        case .customer: return "Could not identify one billing email."
        case .duplicate: return "These receipts have the same number."
        case .adjustment: return "Use paid monthly receipts without refunds, credits or adjustments."
        case .mismatch: return "Use the same service, billing email and currency. Keep examples separate."
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Payment import hint")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        busy = true
        bill = nil
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                bill = try await Task.detached(priority: .userInitiated) {
                    try ReceiptReader.compare(urls, now: Date())
                }.value
            } catch { problem = error as? PaidComparison.Problem ?? .files }
        }
    }
}
