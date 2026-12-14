import Foundation

struct OrcaPreflight: Sendable {
    static let services = ["claude", "codex"]
    struct Link: Sendable {
        let selected: String
        let available: Set<String>
    }
    let readings: DashboardReadings
    let links: [String: Link]
    let checked: Date
    struct Activity: Sendable, Equatable {
        var working = 0
        var waiting = 0
    }
    var activity: [String: Activity]? = nil

    struct Advice {
        let selected: DashboardPlan.Entry
        let alternative: DashboardPlan.Entry?
        let label: String
    }

    func advice(vendor: String, book: DashboardBook, minutes: Int, fable: Bool, now: Date,
                session: DashboardSession = .init()) -> Advice? {
        guard (0...WorkForecast.maxAge).contains(now.timeIntervalSince(checked)),
              let link = links[vendor], link.available.contains(link.selected),
              let anchor = readings.report.accounts.first(where: { $0.vendor == vendor && $0.dashboardID == link.selected })
        else { return nil }
        let label = vendor == "claude" && fable ? "Fable" : "wk"
        let plan = DashboardPlan(book: book, export: readings.report, anchor: anchor, label: label,
                                 now: now, minutes: minutes, history: readings.history, session: session)
        guard let current = plan.entries.first(where: { $0.row.dashboardID == link.selected }) else { return nil }
        var alternative: DashboardPlan.Entry?
        if (current.state == .full || current.fit.atRisk),
           let group = book.profile(anchor).folder, book.folders.contains(where: { $0.id == group }) {
            alternative = plan.entries.first {
                guard $0.id != anchor.id, link.available.contains($0.row.dashboardID),
                      case .likely = $0.fit else { return false }
                return true
            }
        }
        return Advice(selected: current, alternative: alternative, label: label)
    }
}
