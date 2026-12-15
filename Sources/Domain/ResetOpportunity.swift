import Foundation

/// A reset is a deadline, not a promise about capacity in the next cycle.
/// Only repeated, measured unused capacity can change the order of peers.
struct ResetOpportunity {
    let label: String
    let remaining: Int
    let startBy: Date
    let repeated: Bool

    static func assess(_ row: StatusExport.Account, label: String, history: QuotaHistory?,
                       minutes: Int, now: Date, until: Date?, margin: QuotaReplay.Margin?,
                       active: Bool, example: Bool) -> Self? {
        guard !active, WorkForecast.durations.contains(minutes),
              example || !OrcaPreflight.services.contains(row.vendor) || row.uniqueLogin == true,
              row.dashboardState(label: label, current: true, now: now).0 == .ready else { return nil }
        let duration = Double(minutes) * 60
        let end = now.addingTimeInterval(duration)
        let windows = row.workWindows(label)
        guard windows.allSatisfy({ ($0.resetAt ?? .distantPast) > end }),
              let first = windows.min(by: { ($0.resetAt ?? .distantFuture) < ($1.resetAt ?? .distantFuture) }),
              let reset = first.resetAt, reset.timeIntervalSince(now) <= 6 * 3600,
              first.usedPercent <= 70, (margin?.remaining ?? 1) > 0,
              (until ?? .distantPast) > end || margin?.conditional == false else { return nil }
        // Round down to a whole minute and leave the exact reset instant out.
        let latest = min(until ?? reset, reset).addingTimeInterval(-duration - 1)
        guard latest > now else { return nil }
        let points = history?.comparable(row, window: first, allowLegacy: false) ?? []
        var repeated = false
        if first.label == "wk", row.plan != nil || first.limit != nil {
            let cycles = SubscriptionReview(samples: points, now: now).cycles.suffix(2)
            if cycles.count == 2, let recent = cycles.last, let prior = cycles.first {
                repeated = cycles.allSatisfy { $0.used <= 0.70 } &&
                    abs(reset.timeIntervalSince(recent.end) - 604800) < 7200 &&
                    abs(recent.end.timeIntervalSince(prior.end) - 604800) < 7200
            }
        }
        return Self(label: first.label, remaining: 100 - first.usedPercent,
                    startBy: latest, repeated: repeated)
    }

    /// Only surface a relevant expiring pass. Never suggest redeeming it
    /// while a scheduled reset can free the same quota first.
    static func expiringPass(_ row: StatusExport.Account, book: DashboardBook, labels: Set<String>,
                             now: Date, reset: Date) -> ResetPass? {
        guard !labels.isEmpty else { return nil }
        let manual = book.profile(row).passes
        return (manual.isEmpty ? row.passes ?? [] : manual).filter { pass in
            guard pass.count > 0, !pass.unavailable, let expiry = pass.expiry,
                  expiry > now, expiry < reset, expiry.timeIntervalSince(now) <= 86400 else { return false }
            switch pass.scope {
            case .all: return true
            case .common: return labels.isSubset(of: ["5h", "wk"])
            case .fable: return labels == ["Fable"]
            case .unknown: return false
            }
        }.min { ($0.expiry ?? .distantFuture) < ($1.expiry ?? .distantFuture) }
    }
}
