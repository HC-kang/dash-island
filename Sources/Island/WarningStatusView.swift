#if !ISLAND_DASHBOARD && !ISLAND_SPLIT
import SwiftUI

struct WarningStatusView: View {
    @ObservedObject var history = WarningHistory.shared
    @Environment(\.islandTheme) private var theme
    @State private var expanded = false
    @State private var testing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(DeskColor.rule).frame(height: 1)
            HStack {
                switch history.access {
                case .checking: Text("Checking macOS notifications")
                case .undecided: Text("Notification permission not requested")
                case .off: Label("Notifications off in macOS", systemImage: "bell.slash")
                case .quiet: Label("Banners off in macOS", systemImage: "bell.slash")
                case .on: Label("Notifications allowed", systemImage: "bell.badge")
                }
                Spacer()
                if history.access == .off || history.access == .quiet {
                    Button("System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if history.access != .off {
                    Button(history.access == .undecided ? "Allow and test" : "Send test") {
                        testing = true
                        Task {
                            await history.sendTest()
                            testing = false
                        }
                    }.disabled(testing || history.access == .checking)
                }
            }.fontWeight(.medium).controlSize(.small)
            if let test = history.test {
                HStack {
                    Text("Test notification")
                    Spacer()
                    state(test)
                }.foregroundStyle(DeskColor.muted)
            }
            if history.records.isEmpty {
                Text("No limit warnings in the last 7 days. Tests are excluded.")
                    .foregroundStyle(DeskColor.muted)
            } else {
                DisclosureGroup("Limit warnings in the last 7 days (\(history.records.count))", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(history.records.reversed()) { row in
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.early ? "Within 45 min" : "Within 20 min").fontWeight(.medium)
                                    Text(row.sent.formatted(.dateTime.month().day().hour().minute().locale(.ui)))
                                        .foregroundStyle(DeskColor.muted)
                                }.fixedSize()
                                Spacer(minLength: 0)
                                VStack(alignment: .trailing, spacing: 3) {
                                    state(row)
                                    if let at = row.full, let delivered = row.delivered, at > delivered {
                                        Text("100% observed +\(Int(ceil(at.timeIntervalSince(delivered)/60))) min")
                                            .foregroundStyle(theme.accent.ink)
                                    }
                                }.multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                            }.monospacedDigit()
                        }
                        Text("Warning evidence note")
                            .foregroundStyle(DeskColor.muted).fixedSize(horizontal: false, vertical: true)
                    }.padding(.top, 6)
                }
            }
        }
        .font(.system(size: 12))
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private func refresh() async {
        // Snapshot tools have no application bundle or notification identity.
        guard Bundle.main.bundleIdentifier != nil else { return }
        await history.refresh()
    }

    private func state(_ row: WarningReceipt) -> Text {
        switch row.state {
        case .requesting: return Text("Awaiting acknowledgement")
        case .blocked: return Text("Permission denied")
        case .failed: return Text("Request failed")
        case .accepted: return Text("Accepted by macOS, delivery unconfirmed")
        case .delivered: return Text("In Notification Center")
        case .opened: return Text("Opened from notification")
        }
    }
}
#endif
