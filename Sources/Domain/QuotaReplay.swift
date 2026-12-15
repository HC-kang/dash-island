import Foundation

/// Compare each limit with its own largest measured rise. Independent peaks
/// need not coincide. Never transfer a percentage to a different subscription.
enum QuotaReplay: Equatable {
    struct Peak: Equatable {
        let start: Date
        let end: Date
        let points: Int
        let conditional: Bool
    }

    struct Margin: Equatable {
        let window: StatusExport.Window
        let peak: Peak
        var conditional: Bool
        var remaining: Int { 100 - window.usedPercent - peak.points }
    }

    case measured(Margin)
    case reset(Date)
    case full(String)
    case refresh
    case missing(String)

    // A two-pointer pass over validated chronological archive samples. Allow
    // one quarter of a duration (at most one bucket) of sampling slack.
    static func peak(_ samples: [QuotaHistory.Sample], vendor: String, label: String,
                     now: Date, minutes: Int) -> Peak? {
        guard WorkForecast.durations.contains(minutes) else { return nil }
        let span = Double(minutes * 60)
        let minimum = span - min(QuotaHistory.bucket, span / 4)
        let cutoff = now.addingTimeInterval(-7 * 86400)
        var first = 0
        var best: Peak?
        for (i, point) in samples.enumerated() {
            guard point.at >= cutoff, point.at <= now, (0...1).contains(point.used),
                  let reset = point.resetAt, reset > point.at else { first = i + 1; continue }
            guard first < i else { continue }
            let prev = samples[i - 1]
            let gap = point.at.timeIntervalSince(prev.at)
            // Match DashboardTrend. Providers may reconstruct the same reset
            // from a countdown with subsecond variation between polls.
            guard gap > 0, gap <= 2 * QuotaHistory.bucket, point.used >= prev.used,
                  let boundary = samples[first].resetAt,
                  DashboardTrend.sameReset(boundary, reset, vendor: vendor, label: label,
                                           observed: point.at, tolerance: vendor == "claude" ? 1 : 0) else { first = i; continue }
            while first < i && point.at.timeIntervalSince(samples[first].at) > span { first += 1 }
            let a = samples[first]
            guard point.at.timeIntervalSince(a.at) >= minimum else { continue }
            let delta = Int(ceil((point.used - a.used) * 100 - 1e-9))
            if delta > 0, delta >= (best?.points ?? 0) {
                let conditional = a.basis == nil || (a.basis?.tier == nil && a.basis?.limit == nil)
                best = Peak(start: a.at, end: point.at, points: delta, conditional: conditional)
            }
        }
        return best
    }

    static func assess(_ row: StatusExport.Account, label: String, minutes: Int, now: Date, generated: Date,
                       history: QuotaHistory?, example: Bool = false) -> Self {
        let current = row.current(at: now, generated: generated)
        let (state, full) = row.dashboardState(label: label, current: current, now: now)
        if let blocked = full.first { return .full(blocked.label) }
        guard state == .ready, WorkForecast.durations.contains(minutes) else { return .refresh }
        let windows = row.workWindows(label)
        if let reset = windows.compactMap(\.resetAt).min(), reset <= now.addingTimeInterval(Double(minutes * 60)) {
            return .reset(reset)
        }
        var tightest: Margin?
        var missing: String?
        var conditional = false
        for w in windows {
            let samples = example ? DashboardHistory.example(w, now: now) : history?.comparable(row, window: w, allowLegacy: true) ?? []
            guard let peak = peak(samples, vendor: row.vendor, label: w.label, now: now, minutes: minutes) else {
                missing = missing ?? w.label
                continue
            }
            conditional = conditional || peak.conditional
            let margin = Margin(window: w, peak: peak, conditional: conditional)
            if margin.remaining < (tightest?.remaining ?? Int.max) { tightest = margin }
        }
        // A known shortfall matters even if other limits have no history.
        if var tightest, tightest.remaining <= 0 || missing == nil {
            tightest.conditional = conditional
            return .measured(tightest)
        }
        return .missing(missing ?? label)
    }
}
