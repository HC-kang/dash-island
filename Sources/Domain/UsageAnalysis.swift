import Foundation

/// One verified account, one model, one chart interval. Keep counters only:
/// no prompts, event IDs, session identifiers or per-call arrays.
struct UsageComposition: Sendable {
    var tokens = UsageTokens()
    var records = 0
    var unpricedTokens: Int64 = 0
    var amount = DashboardActivity.Bin()

    mutating func record(_ tokens: UsageTokens, cost: Double?) {
        self.tokens = self.tokens + tokens
        records += 1
        if cost == nil { unpricedTokens += tokens.total }
        amount.add(tokens.total, cost)
    }
}

struct ModelSeries: Sendable {
    var total = UsageComposition()
    var bins = [Int: UsageComposition]()

    mutating func record(_ tokens: UsageTokens, cost: Double?, index: Int) {
        total.record(tokens, cost: cost)
        bins[index, default: .init()].record(tokens, cost: cost)
    }
}

struct UsageAnalysis {
    struct Key: Hashable {
        let account: String
        let model: String
    }
    struct Line: Identifiable {
        let id: Key
        let vendor: String
        let account: String
        let volume: UsageComposition
        let prior: DashboardActivity.Bin?

        func increase(money: Bool) -> Double? {
            guard let prior, let before = prior.value(money), let after = volume.amount.value(money),
                  !money || !(prior.unpriced || volume.amount.unpriced), after > before else { return nil }
            return after - before
        }
        var model: String { id.model.isEmpty ? String(localized: "Other models") : id.model }
    }

    /// Never infer an increase from absent telemetry. Compare only model
    /// streams observed on both sides and keep the account boundary intact.
    func largestIncrease(money: Bool) -> Line? {
        lines.filter { $0.increase(money: money) != nil }
            .max { ($0.increase(money: money) ?? 0) < ($1.increase(money: money) ?? 0) }
    }

    let start, end: Date
    let lines: [Line]
    let total: DashboardActivity.Bin
    let previous: DashboardActivity.Bin?
    let partial: Bool
    let unpricedTokens: Int64

    static func peak(_ data: GroupActivity, money: Bool) -> Int? {
        let bins = data.combined.bins
        return bins.indices.filter { bins[$0].value(money) ?? 0 > 0 }
            .max { (bins[$0].value(money) ?? 0) < (bins[$1].value(money) ?? 0) }
    }

    init(data: GroupActivity, rows: [StatusExport.Account], interval: Int?, money: Bool) {
        let index = interval.flatMap { data.combined.bins.indices.contains($0) ? $0 : nil }
        let step = data.range.seconds / Double(data.range.bins)
        let origin = data.at.addingTimeInterval(-data.range.seconds)
        start = origin.addingTimeInterval(Double(index ?? 0) * step)
        end = index.map { origin.addingTimeInterval(Double($0 + 1) * step) } ?? data.at
        total = index.map { data.combined.bins[$0] } ?? data.combined.total
        previous = index.flatMap { $0 > 0 ? data.combined.bins[$0 - 1] : nil }
        var result = [Line]()
        let peers = Dictionary(grouping: rows) { [$0.vendor, $0.label] }
        for row in rows {
            guard let activity = data.accounts[row.dashboardID] else { continue }
            let names = peers[[row.vendor, row.label]] ?? []
            let ordinal = names.firstIndex { $0.dashboardID == row.dashboardID } ?? 0
            let name = names.count > 1 ? row.label + " (\(ordinal + 1))" : row.label
            for (model, series) in activity.models {
                let volume: UsageComposition
                if let index {
                    guard let bin = series.bins[index] else { continue }
                    volume = bin
                } else { volume = series.total }
                result.append(Line(id: Key(account: row.dashboardID, model: model),
                                   vendor: row.vendor, account: name, volume: volume,
                                   prior: index.flatMap { activity.notice == nil && !model.isEmpty ? series.bins[$0 - 1]?.amount : nil }))
            }
        }
        lines = result.sorted {
            let a = $0.volume.amount.value(money) ?? -1, b = $1.volume.amount.value(money) ?? -1
            if a != b { return a > b }
            return ($0.vendor, $0.account, $0.model, $0.id.account) < ($1.vendor, $1.account, $1.model, $1.id.account)
        }
        partial = data.partial || result.reduce(Int64(0)) { $0 + $1.volume.tokens.total } != total.tokens
        unpricedTokens = result.reduce(0) { $0 + $1.volume.unpricedTokens }
    }

    /// A missing capture is not evidence of zero use. Never compare partial prices.
    func change(money: Bool) -> Double? {
        guard !partial, let previous, let baseline = previous.value(money), baseline > 0,
              let value = total.value(money), !money || !(previous.unpriced || total.unpriced) else { return nil }
        return value / baseline - 1
    }

    /// Labels are user-controlled. Keep them as literal text in spreadsheet apps.
    static func csvField(_ raw: String) -> String {
        let flat = raw.components(separatedBy: .newlines).joined(separator: " ")
        let first = flat.trimmingCharacters(in: .whitespacesAndNewlines).first
        let prefix = first.map { "=+-@".contains($0) } == true || flat.hasPrefix("\t") ? "'" : ""
        return "\"" + prefix + flat.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    func csv(example: Bool) -> Data {
        let field = Self.csvField
        let from = start.ISO8601Format(), to = end.ISO8601Format()
        var output = "\u{feff}start_utc,end_utc,source,partial,service,account,model,records,input,output,cache_write,cache_read,total_tokens,unpriced_tokens,api_equivalent_usd,price_coverage\r\n"
        for line in lines {
            let v = line.volume, t = v.tokens
            let coverage = v.amount.usd == nil ? "unpriced" : v.amount.unpriced ? "partial" : "complete"
            let values = [from, to, example ? "example" : "local", partial ? "true" : "false",
                          field(line.vendor), field(line.account), field(line.model), String(v.records),
                          String(t.input), String(t.output), String(t.cacheWrite), String(t.cacheRead),
                          String(t.total), String(v.unpricedTokens), v.amount.usd.map { String($0) } ?? "", coverage]
            output += values.joined(separator: ",") + "\r\n"
        }
        return Data(output.utf8)
    }
}

extension DashboardActivity.Bin {
    func value(_ money: Bool) -> Double? {
        guard hasData else { return nil }
        return money ? usd : Double(tokens)
    }
}

extension UsageAnalysis {
    struct Surge {
        let id: Key
        let index: Int
        let baseline: Double
        let observed: Double
        let count: Int
        var delta: Double { observed - baseline }
    }

    /// Rank excess above the preceding active intervals, not raw volume.
    /// The median and median absolute deviation resist a single large run.
    static func surge(_ data: GroupActivity, money: Bool) -> Surge? {
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        }
        var best: Surge?
        for account in data.accounts.keys.sorted() {
            guard let activity = data.accounts[account], activity.notice == nil else { continue }
            for model in activity.models.keys.sorted() where !model.isEmpty {
                guard let bins = activity.models[model]?.bins, bins.count >= 6 else { continue }
                var history = [Double]()
                for index in bins.keys.sorted() {
                    guard let bin = bins[index]?.amount, !money || !bin.unpriced,
                          let value = bin.value(money), value.isFinite, value > 0 else { continue }
                    defer {
                        if history.count == 12 { history.removeFirst() }
                        history.append(value)
                    }
                    guard history.count >= 5 else { continue }
                    let typical = median(history)
                    let delta = value - typical
                    guard value >= 2 * typical, delta >= (money ? 1 : 100_000),
                          delta >= 4.5 * median(history.map { abs($0 - typical) }) else { continue }
                    if delta > (best?.delta ?? 0) || (delta == best?.delta && index > (best?.index ?? -1)) {
                        best = Surge(id: Key(account: account, model: model), index: index,
                                     baseline: typical, observed: value, count: history.count)
                    }
                }
            }
        }
        return best
    }
}
