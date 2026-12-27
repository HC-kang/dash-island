import Foundation

/// Used-fraction history per window label for one account, for the detail
/// panel and dashboard. Keep the latest observation per 15 minutes, splitting
/// buckets at resets. Optional fields keep the original files readable.
struct QuotaHistory: Codable, Equatable, Sendable {
    struct Basis: Codable, Equatable, Sendable {
        let tier: String?
        let limit: Int64?
    }

    struct Sample: Codable, Equatable, Sendable {
        var at: Date
        var used: Double
        var resetAt: Date? = nil
        var bucketStart: Date? = nil
        var basis: Basis? = nil
        // Only the anchor carries the common limits confirmed in this poll.
        // A historical weekly point alone cannot prove a weekly-only plan.
        var scope: [String]? = nil
    }

    static let bucket: TimeInterval = 15 * 60
    /// Two buckets. A longer gap between samples breaks the record.
    static let maxGap: TimeInterval = 2 * bucket
    static let retention: TimeInterval = 31 * 86_400

    var samples: [String: [Sample]] = [:]

    mutating func record(window: String, used: Double, at: Date, resetAt: Date? = nil, basis: Basis? = nil, scope: [String]? = nil, vendor: String? = nil) {
        var list = samples[window] ?? []
        guard used.isFinite, list.last.map({ $0.at <= at }) ?? true else { return }
        var sample = Sample(at: at, used: min(max(used, 0), 1), resetAt: resetAt, basis: basis, scope: scope)
        func sameCycle(_ prior: Date?) -> Bool {
            guard let prior, let resetAt else { return prior == resetAt }
            return DashboardTrend.sameReset(prior, resetAt, vendor: vendor, label: window, observed: at)
        }
        if let last = list.last,
           at.timeIntervalSince(last.bucketStart ?? last.at) < Self.bucket,
           last.basis == basis, sameCycle(last.resetAt), sample.used >= last.used {
            sample.bucketStart = last.bucketStart ?? last.at
            list[list.count - 1] = sample
        } else {
            list.append(sample)
        }
        let cutoff = at.addingTimeInterval(-Self.retention)
        samples[window] = list.filter { $0.at >= cutoff }
    }

    /// Do not mix old and new plans after an observed change, even when the
    /// user later returns to the original tier. Legacy history remains usable
    /// only as a conditional replay, never to size a subscription.
    func comparable(_ row: StatusExport.Account, window: StatusExport.Window,
                    allowLegacy: Bool) -> [Sample] {
        let list = samples[window.label] ?? []
        let current = Basis(tier: row.plan, limit: window.limit)
        let cut = list.lastIndex { sample in
            guard let basis = sample.basis else { return !allowLegacy }
            return basis != current
        }
        return cut.map { Array(list.dropFirst($0 + 1)) } ?? list
    }

    func series(window: String, days: Int, now: Date) -> [Sample] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return (samples[window] ?? []).filter { $0.at >= cutoff && $0.at <= now }
    }

    /// The sample closest to `date`, or nil when none lies within `tolerance`
    /// (a gap in the record reads as no value, not as a guess).
    static func nearest(_ samples: [Sample], to date: Date, within tolerance: TimeInterval = maxGap) -> Sample? {
        guard let best = samples.min(by: { abs($0.at.timeIntervalSince(date)) < abs($1.at.timeIntervalSince(date)) }),
              abs(best.at.timeIntervalSince(date)) <= tolerance
        else { return nil }
        return best
    }
}
