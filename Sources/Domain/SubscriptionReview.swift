import Foundation

/// Estimate the unused share at a scheduled reset, never an invoice or
/// a sum of percentages across accounts. Require evidence on both sides.
struct SubscriptionReview {
    struct Cycle: Equatable {
        let end: Date
        let used: Double
    }
    let cycles: [Cycle]
    var underused: Bool { cycles.count >= 2 && cycles.allSatisfy { $0.used < 0.3 } }
    var mean: Double? { cycles.isEmpty ? nil : cycles.map(\.used).reduce(0, +) / Double(cycles.count) }

    init(samples: [QuotaHistory.Sample], now: Date) {
        let week: TimeInterval = 604800
        var found = [Cycle]()
        var previous: QuotaHistory.Sample?
        var earlyReset = false
        for sample in samples where sample.at <= now {
            defer { previous = sample }
            guard let prior = previous, let end = prior.resetAt, let next = sample.resetAt else {
                earlyReset = false
                continue
            }
            if abs(next.timeIntervalSince(end)) < 60 {
                if sample.used + 0.01 < prior.used { earlyReset = true }
                continue
            }
            defer { earlyReset = false }
            guard !earlyReset, (0...1).contains(prior.used), (0...1).contains(sample.used),
                  (0...30 * 86400).contains(now.timeIntervalSince(end)),
                  (0...1800).contains(end.timeIntervalSince(prior.at)),
                  (0...86400).contains(sample.at.timeIntervalSince(end)),
                  abs(next.timeIntervalSince(end) - week) < 7200,
                  found.last.map({ end.timeIntervalSince($0.end) > week - 7200 }) ?? true
            else { continue }
            found.append(Cycle(end: end, used: prior.used))
        }
        cycles = found
    }

    /// Unknown weekly capacity is not implied by a matching plan name.
    /// Even a hypothetical comparison needs one explicit group and tier.
    static func comparable(_ rows: [StatusExport.Account], book: DashboardBook) -> Bool {
        guard rows.count > 1, let first = rows.first, let folder = book.profile(first).folder,
              book.folders.contains(where: { $0.id == folder }),
              let tier = first.plan, StatusExport.Account.tier(tier) == tier, tier != "Max",
              Set(rows.map(\.dashboardID)).count == rows.count else { return false }
        let limits = rows.compactMap { $0.windows.first(where: { $0.label == "wk" })?.limit }
        guard limits.isEmpty || (limits.count == rows.count && Set(limits).count == 1 && (limits.first ?? 0) > 0)
        else { return false }
        return rows.allSatisfy {
            $0.uniqueLogin != false && $0.vendor == first.vendor && book.profile($0).folder == folder &&
            $0.plan == tier && StatusExport.Account.tier(book.tier($0)) == tier &&
            $0.windows.filter { $0.label == "wk" }.count == 1
        }
    }

    /// A volume-only counterfactual. Require two matching reset weeks.
    /// Never compare different services or assume a multiplier for a tier.
    static func equalCapacityCount(_ members: [Self]) -> Int? {
        guard members.count > 1, let first = members.first, first.cycles.count >= 2 else { return nil }
        var peak = 0.0
        for cycle in first.cycles {
            var total = 0.0
            for member in members {
                guard member.cycles.count == first.cycles.count,
                      let match = member.cycles.first(where: { abs($0.end.timeIntervalSince(cycle.end)) <= 3600 })
                else { return nil }
                total += match.used
            }
            peak = max(peak, total)
        }
        return max(1, Int(ceil(peak - 1e-10)))
    }

    static func example(_ index: Int, now: Date) -> Self {
        let values = index.isMultiple(of: 2) ? [0.16, 0.24, 0.18] : [0.61, 0.68, 0.70]
        var samples = [QuotaHistory.Sample]()
        for (i, used) in values.enumerated() {
            let end = now.addingTimeInterval(-Double(15 - 7 * i) * 86400)
            samples.append(.init(at: end.addingTimeInterval(-120), used: used, resetAt: end))
            samples.append(.init(at: end.addingTimeInterval(120), used: 0, resetAt: end.addingTimeInterval(604800)))
        }
        return Self(samples: samples, now: now)
    }
}
