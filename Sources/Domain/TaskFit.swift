import Foundation

/// Can one current account carry this task? A reset is a boundary for
/// re-evaluation, never evidence of capacity beyond the current window.
enum TaskFit: Equatable {
    case likely(window: String, until: Date)
    case checkReset(Date)
    case unknown
    case interruption(String, Date)

    var atRisk: Bool {
        if case .interruption = self { return true }
        return false
    }

    var order: Int {
        switch self {
        case .likely: return 0
        case .checkReset: return 1
        case .unknown: return 2
        case .interruption: return 3
        }
    }

    static func assess(_ row: StatusExport.Account, label: String, now: Date, minutes: Int,
                       history: QuotaHistory?, session: DashboardSession, example: Bool) -> Self {
        guard WorkForecast.durations.contains(minutes), let observed = row.lastSuccessAt,
              (0...WorkForecast.maxAge).contains(now.timeIntervalSince(observed)),
              row.dashboardState(label: label, current: true, now: now).0 == .ready else { return .unknown }
        let end = now.addingTimeInterval(Double(minutes * 60))
        let windows = row.windows.filter {
            $0.label == label || (row.vendor != "agy" && ["5h", "wk", "mo"].contains($0.label))
        }
        var risk: (String, Date)?
        var boundary = Date.distantFuture
        var limiting = label
        var missing = false
        for w in windows {
            guard let reset = w.resetAt else { return .unknown }
            let key = w.label
            let local = session.readings[row.dashboardID]?[key] ?? []
            // Merge only the last hour needed for a rate. A live sample wins
            // over a 15-minute history bucket at the same timestamp.
            var samples: [Date: QuotaHistory.Sample] = [:]
            if session.allowsArchive(row, label: key), let archived = history?.samples[key] {
                for point in archived.reversed() {
                    if point.at < observed.addingTimeInterval(-3600) { break }
                    if point.at <= observed { samples[point.at] = point }
                }
            }
            for point in local where point.at <= observed { samples[point.at] = point }
            let series = example ? DashboardTrend.example(w, now: now) : samples.values.sorted { $0.at < $1.at }
            let trend = DashboardTrend(samples: series, window: w, at: observed, current: true, now: now, vendor: row.vendor)
            let pace = DashboardPace(window: w, rate: trend.rate, now: now, reliable: true, observedAt: observed)
            guard pace.rate != nil else { missing = true; continue }
            if let out = pace.exhausts, out <= end, out < (risk?.1 ?? .distantFuture) {
                risk = (key, out)
            }
            if (pace.exhausts ?? reset) < boundary {
                boundary = pace.exhausts ?? reset
                limiting = key
            }
        }
        if let risk { return .interruption(risk.0, risk.1) }
        if missing || boundary == .distantFuture { return .unknown }
        if boundary <= end { return .checkReset(boundary) }
        return .likely(window: limiting, until: boundary)
    }
}
