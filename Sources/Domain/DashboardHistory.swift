import Foundation

enum ChartRange: Int, CaseIterable, Sendable {
    case hour = 1, day = 24, week = 168, month = 720
    var seconds: TimeInterval { Double(rawValue) * 3600 }
    /// Length of one interval.
    var step: TimeInterval { seconds / Double(bins) }
    /// Start of an interval on a chart that ends at `end`. `bins` gives the end itself.
    func start(of index: Int, endingAt end: Date) -> Date {
        end.addingTimeInterval(-seconds).addingTimeInterval(Double(index) * step)
    }
    var bins: Int {
        switch self {
        case .hour: return 12
        case .day: return 24
        case .week: return 56
        case .month: return 30
        }
    }
    var label: String {
        switch self {
        case .hour: return String(localized: "1 hour")
        case .day: return String(localized: "24 hours")
        case .week: return String(localized: "7 days")
        case .month: return String(localized: "30 days")
        }
    }
}

/// Display history is allowed to cross resets. The rate estimator is not.
struct DashboardHistory {
    typealias Sample = QuotaHistory.Sample
    let samples: [Sample]
    let resets: [Date]
    let drops: [Date]
    let start: Date
    let now: Date
    let range: ChartRange

    init(_ archive: [Sample], live: [Sample], window: StatusExport.Window,
         latest: Date?, now: Date, range: ChartRange) {
        self.now = now
        self.range = range
        let start = now.addingTimeInterval(-range.seconds)
        self.start = start
        var byDate = [Date: Sample]()
        for sample in archive + live where sample.at >= start && sample.at <= now && (0...1).contains(sample.used) {
            byDate[sample.at] = sample
        }
        if let date = latest, date >= start, date <= now, window.cached != true, window.blocked != true {
            byDate[date] = Sample(at: date, used: Double(window.usedPercent) / 100, resetAt: window.resetAt)
        }
        samples = byDate.values.sorted { $0.at < $1.at }
        var resets = Set<Date>(), drops = [Date]()
        for (a,b) in zip(samples, samples.dropFirst()) {
            if let reset = a.resetAt, reset > a.at, reset <= b.at {
                resets.insert(reset)
            } else if a.used > b.used + 0.005 {
                // Old archives have no reset timestamps. A drop is not proof of a reset.
                drops.append(b.at)
            }
        }
        self.resets = resets.sorted()
        self.drops = drops
    }

    /// One limit of an account, or its example curve.
    init(row: StatusExport.Account, window: StatusExport.Window, archive: [Sample], live: [Sample],
         now: Date, range: ChartRange, example: Bool) {
        self.init(example ? Self.example(window, now: now) : archive,
                  live: example ? DashboardTrend.example(window, now: now) : live,
                  window: window, latest: example ? now : row.lastSuccessAt, now: now, range: range)
    }

    /// Samples to draw as one line each, split at gaps and resets.
    var runs: [[Sample]] {
        samples.reduce(into: []) { runs, sample in
            if let last = runs.last?.last, Self.connects(last, sample) { runs[runs.count - 1].append(sample) }
            else { runs.append([sample]) }
        }
    }

    static func connects(_ a: Sample, _ b: Sample) -> Bool {
        b.at.timeIntervalSince(a.at) <= 2700 && b.used >= a.used - 0.005 &&
            !(a.resetAt.map { $0 > a.at && $0 <= b.at } ?? false)
    }

    static func example(_ window: StatusExport.Window, now: Date) -> [Sample] {
        let reset = now.addingTimeInterval(-4 * 86400)
        let last = max(0, Double(window.usedPercent) / 100 - 0.15)
        return (5...2880).reversed().map { i in
            let date = now.addingTimeInterval(-Double(i) * 900)
            let age = reset.timeIntervalSince(date)
            let f = age > 0 ? 1 - age.truncatingRemainder(dividingBy: 604800) / 604800 : -age / 345600
            let value = (0.8 * f + 0.2 * pow(f, 3)) * (age > 0 ? 0.94 : last)
            return Sample(at: date, used: value, resetAt: age > 0 ? reset : window.resetAt)
        }
    }
}

struct DashboardPace {
    let rate: Double?
    let exhausts: Date?
    let budget: Double?
    let daily: Bool
    var awaitingReading = false

    init(window: StatusExport.Window, rate: Double?, now: Date, reliable: Bool, observedAt: Date? = nil) {
        guard reliable, let reset = window.resetAt, reset > now, window.usedPercent < 100 else {
            self.rate = nil; exhausts = nil; budget = nil; daily = false
            return
        }
        let hours = reset.timeIntervalSince(now) / 3600
        daily = hours >= 24
        let left = Double(100 - window.usedPercent)
        let anchor = min(observedAt ?? now, now)
        let candidate = rate.flatMap { $0 > 0 ? anchor.addingTimeInterval(left / $0 * 3600) : nil }
        if let candidate, candidate <= now {
            awaitingReading = true
            self.rate = nil; exhausts = nil; budget = nil
            return
        }
        budget = left / hours * (daily ? 24 : 1)
        self.rate = rate
        exhausts = candidate.flatMap { $0 < reset ? $0 : nil }
    }
}

struct DashboardActivity: Sendable {
    struct Bin: Sendable {
        var tokens: Int64 = 0
        var usd: Double?
        var unpriced = false
        mutating func merge(_ other: Self) {
            tokens += other.tokens
            if let cost = other.usd { usd = (usd ?? 0) + cost }
            unpriced = unpriced || other.unpriced
        }

        var hasData: Bool { tokens > 0 || usd != nil || unpriced }
        /// Fixed words for exports, never shown in the app.
        var priceCoverage: String { usd == nil ? "unpriced" : unpriced ? "partial" : "complete" }

        /// At least double, by an amount worth a look: $1 or 100,000 tokens.
        static func isMaterialRise(from before: Double, to value: Double, money: Bool) -> Bool {
            value >= 2 * before && value - before >= (money ? 1 : 100_000)
        }

        mutating func add(_ count: Int64, _ cost: Double?) {
            tokens += count
            if let cost, cost.isFinite, cost >= 0 { usd = (usd ?? 0) + cost }
            else { unpriced = true }
        }
    }
    var bins: [Bin]
    private(set) var models = [String: ModelSeries]()
    var total = Bin()
    var notice: String?

    init(events: [LocalUsageEvent], catalog: UsagePriceCatalog?, now: Date, range: ChartRange,
         since: Date, notice: String? = nil) {
        bins = Array(repeating: Bin(), count: range.bins)
        self.notice = notice
        for event in events where event.date >= since {
            record(event, catalog: catalog, now: now, range: range)
        }
    }

    @discardableResult
    mutating func record(_ event: LocalUsageEvent, catalog: UsagePriceCatalog?, now: Date, range: ChartRange) -> (cost: Double?, index: Int)? {
        let start = now.addingTimeInterval(-range.seconds)
        guard event.date >= start, event.date <= now, event.tokens.valid else { return nil }
        let cost = event.dollars(catalog)
        let index = min(bins.count - 1, Int(event.date.timeIntervalSince(start) / range.seconds * Double(bins.count)))
        bins[index].add(event.tokens.total, cost)
        total.add(event.tokens.total, cost)
        models[models.boundedKey(event.model, limit: 64), default: .init()].record(event.tokens, cost: cost, index: index)
        return (cost, index)
    }

    static func example(now: Date, range: ChartRange, key: String = "") -> Self {
        Self(events: exampleEvents(now: now, range: range, key: key), catalog: nil, now: now, range: range, since: .distantPast)
    }

    static func exampleEvents(now: Date, range: ChartRange, key: String) -> [LocalUsageEvent] {
        let seed = key.utf8.reduce(0) { ($0 * 31 + Int($1)) % 127 }
        let scale = 3000 + seed * 120
        let price = Double(1 + seed % 5)
        var events = [LocalUsageEvent]()
        for i in 0..<range.bins {
            let at = now.addingTimeInterval(-range.seconds * (Double(i) + 0.5) / Double(range.bins))
            let phase = (i * 19 + 7 + seed) % 31
            let count = Int64(phase * ((i + seed) % 5 + 1) * scale)
            let input = count / 4
            let output = count / 8
            let tokens = UsageTokens(input: input, output: output, cacheRead: count - input - output)
            let label = i.isMultiple(of: 3) ? "Sample Pro" : "Sample Fast"
            events.append(LocalUsageEvent(id: String(i), date: at, model: label, tokens: tokens,
                                         reportedDollars: Double(count) * price / 1_000_000))
        }
        if key.hasPrefix("claude/") || key.hasPrefix("codex/") {
            events.removeAll { now.timeIntervalSince($0.date) <= 1800 }
            events += RecentWork.sampleCalls(now: now, key: key)
        }
        return events
    }
}

/// A snapshot of the current membership at one common time. A missing
/// account or price never turns into a measured zero.
struct GroupActivity: Sendable {
    let at: Date
    let range: ChartRange
    let accounts: [String: DashboardActivity]
    var services = [String: DashboardActivity]()
    var combined: DashboardActivity
    var reporting = 0
    var partial = false
    /// Services with a member account, in the usual order.
    var activeServices: [String] { UsageOverview.services.filter { services[$0] != nil } }
    /// Start of one bar. The bar count gives the end of the chart.
    func start(of bin: Int) -> Date { range.start(of: bin, endingAt: at) }

    init(members: [String: String], readings: [String: DashboardActivity], at: Date, range: ChartRange) {
        self.at = at
        self.range = range
        let empty = DashboardActivity(events: [], catalog: nil, now: at, range: range, since: .distantPast)
        combined = empty
        accounts = readings.filter { members[$0.key] != nil && $0.value.bins.count == range.bins }
        for (key, provider) in members {
            if services[provider] == nil { services[provider] = empty }
            guard let activity = accounts[key] else { partial = true; continue }
            if activity.notice != nil { partial = true }
            if activity.total.hasData { reporting += 1 }
            combined.total.merge(activity.total)
            services[provider]?.total.merge(activity.total)
            for i in activity.bins.indices {
                combined.bins[i].merge(activity.bins[i])
                services[provider]?.bins[i].merge(activity.bins[i])
            }
        }
    }
}

extension DashboardActivity.Bin {
    init(tokens: Int64, cost: Double?) {
        self.init()
        add(tokens, cost)
    }
}

extension Dictionary where Key == String {
    /// `model` while there is room for it, else "". Bounds memory for malformed
    /// or high-cardinality local model names.
    func boundedKey(_ model: String, limit: Int) -> String {
        model.utf8.count <= 160 && (count < limit || self[model] != nil) ? model : ""
    }
}
