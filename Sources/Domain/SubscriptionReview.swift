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
            // A later reading can replace the first post-reset observation
            // inside a bucket. Do not lose evidence at the 24-hour boundary.
            let first = sample.bucketStart ?? sample.at
            guard (0...QuotaHistory.bucket).contains(sample.at.timeIntervalSince(first)),
                  !earlyReset, (0...1).contains(prior.used), (0...1).contains(sample.used),
                  (0...30 * 86400).contains(now.timeIntervalSince(end)),
                  (0...1800).contains(end.timeIntervalSince(prior.at)),
                  (0...86400).contains(first.timeIntervalSince(end)),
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

extension SubscriptionReview {
    typealias Row = StatusExport.Account

    /// A renewal review is a prompt to check the subscription, never a
    /// cancellation recommendation. Secondary limits can veto low weekly use.
    struct Renewal: Identifiable {
        let row: Row
        let history: SubscriptionReview
        let pressure: Bool
        let weeks: Int
        enum Check: Equatable {
            case plan, excluded, login, readings, pressure, gap, collecting(Date), ready
        }
        var id: String { row.dashboardID }

        init(row: Row, archive: QuotaHistory?, now: Date, example: Bool) {
            self.row = row
            let week = row.windows.first { $0.label == "wk" }
            let points = week.flatMap { archive?.comparable(row, window: $0, allowLegacy: false) } ?? []
            history = example ? .example(row.id.hasSuffix("-lab") ? 0 : 1, now: now)
                              : .init(samples: points, now: now)
            var expected = example ? history.cycles.last?.end.addingTimeInterval(604800) : week?.resetAt
            var count = 0
            for cycle in history.cycles.reversed() {
                guard let reset = expected, abs(reset.timeIntervalSince(cycle.end) - 604800) < 7200 else { break }
                count += 1
                expected = cycle.end
            }
            weeks = count
            let since = now.addingTimeInterval(-21 * 86400)
            pressure = row.windows.contains { $0.usedPercent >= 80 } || (archive?.samples.values.contains { list in
                list.contains { $0.at >= since && $0.at <= now && $0.used >= 0.8 }
            } ?? false)
        }

        // Use the same gate for explanations, renewal flags and pair scenarios.
        func check(now: Date, generated: Date, book: DashboardBook, example: Bool) -> Check {
            guard let tier = row.plan, StatusExport.Account.tier(tier) == tier, book.tier(row) == tier else { return .plan }
            if ["Free","Enterprise","Edu","Team","Business"].contains(tier) { return .excluded }
            guard row.uniqueLogin == true || example else { return .login }
            guard row.current(at: now, generated: generated),
                  row.windows.allSatisfy({ $0.cached != true && $0.blocked != true && ($0.resetAt ?? .distantPast) > now }),
                  let reset = row.windows.first(where: { $0.label == "wk" })?.resetAt,
                  reset.timeIntervalSince(now) <= 612000 else { return .readings }
            if pressure { return .pressure }
            guard row.dashboardState(label: "wk", current: true, now: now).0 == .ready else { return .readings }
            guard weeks == history.cycles.count else { return .gap }
            guard weeks >= 2 else {
                return .collecting(weeks == 0 ? reset.addingTimeInterval(604800) : reset)
            }
            return .ready
        }

        func eligible(now: Date, generated: Date, book: DashboardBook, example: Bool) -> Bool {
            check(now: now, generated: generated, book: book, example: example) == .ready
        }

        func review(now: Date, generated: Date, book: DashboardBook, example: Bool) -> Bool {
            eligible(now: now, generated: generated, book: book, example: example) &&
            history.underused && row.windows.first(where: { $0.label == "wk" }).map { $0.usedPercent < 30 } == true
        }
    }

    struct Pair {
        let candidate, peer: Renewal
        let peak: Int
    }

    /// Scenario for one pair only. At least 20% weekly headroom must remain
    /// on a single equal allowance, including the current partial week.
    static func pair(_ items: [Renewal], now: Date, generated: Date, book: DashboardBook) -> Pair? {
        let eligible = items.filter { $0.eligible(now: now, generated: generated, book: book, example: false) }
        var best: Pair?
        for a in eligible where a.review(now: now, generated: generated, book: book, example: false) {
            guard DialActivity.quietPeer(verified: a.row.verifiedCallAt, call: a.row.recentCallAt,
                                         increase: a.row.lastIncreaseAt, at: now) else { continue }
            for b in eligible where a.id != b.id {
                guard comparable([a.row,b.row], book: book),
                      let wa = a.row.windows.first(where: { $0.label == "wk" }),
                      let wb = b.row.windows.first(where: { $0.label == "wk" }),
                      let ra = wa.resetAt, let rb = wb.resetAt, abs(ra.timeIntervalSince(rb)) <= 3600,
                      let limit = wa.limit, limit > 0, limit == wb.limit,
                      equalCapacityCount([a.history,b.history]) == 1 else { continue }
                let recorded = zip(a.history.cycles, b.history.cycles).map { $0.used + $1.used }.max() ?? 1
                // Status preserves exact zero and rounds each positive reading
                // to an integer. Bound both rounding errors before reserving 20%.
                let rounded = wa.usedPercent + wb.usedPercent
                let upper = rounded == 0 ? 0 : rounded + 1
                let peak = max(upper, Int(ceil(recorded * 100 - 1e-9)))
                guard peak <= 80, peak < (best?.peak ?? 81) else { continue }
                best = Pair(candidate: a, peer: b, peak: peak)
            }
        }
        return best
    }
}
