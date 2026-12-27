import Foundation

/// Only captured usage. A large context, a loop and a useful long job can
/// look identical. Show the measured change and let the user inspect the task.
struct RecentWork: Sendable {
    typealias Entry = SessionUsage.Entry
    static let lookback: TimeInterval = 2 * InputReview.span

    static func hasBothWindows(since: Date, now: Date) -> Bool {
        now.timeIntervalSince(since) >= lookback
    }

    let at: Date
    let report: SessionUsage
    let incomplete: Set<String>

    struct Item: Identifiable {
        let entry: Entry
        let project: String
        let number: Int
        let active: Bool
        let previous: UsageComposition?
        let money: Bool
        var id: SessionUsage.Key { entry.id }
        var value: Double { entry.amount.value(money) ?? 0 }
        var multiple: Double? {
            guard let before = previous?.amount.value(money), before > 0 else { return nil }
            return value / before
        }
        var surge: Bool {
            guard let previous, entry.calls >= 3, previous.records >= 3,
                  let before = previous.amount.value(money), before > 0 else { return false }
            return DashboardActivity.Bin.isMaterialRise(from: before, to: value, money: money)
        }
        var model: String? {
            entry.models.keys.filter { !$0.isEmpty && entry.models[$0]?.value(money) != nil }.sorted {
                let a = entry.models[$0]?.value(money) ?? 0, b = entry.models[$1]?.value(money) ?? 0
                return a == b ? $0 < $1 : a > b
            }.first
        }

        /// A multiplicative decomposition: volume = calls × average per call.
        /// Compare the two factors only when both intervals are well supported.
        var driver: (calls: Bool, factor: Double)? {
            guard surge, let previous, let multiple else { return nil }
            let calls = Double(entry.calls) / Double(previous.records)
            let average = multiple / calls
            return (calls >= average, max(calls, average))
        }
    }

    func ranked(money: Bool) -> [Item] {
        report.projects(money: money).flatMap { project in
            project.sessions.map { entry in
                let key = entry.id
                let prior = report.prior[key]
                let reliable = !incomplete.contains(key.member) && report.missing[key.member] == nil &&
                    (!money || (!entry.amount.unpriced && prior?.amount.unpriced == false))
                return Item(entry: entry, project: project.name, number: project.numbers[key] ?? 1,
                            active: DialActivity.isRecent(entry.last, at: at),
                            previous: reliable ? prior : nil, money: money)
            }
        }.sorted { a, b in
            if a.active != b.active { return a.active }
            if a.surge != b.surge { return a.surge }
            if a.value != b.value { return a.value > b.value }
            return (a.entry.last, a.project, a.number) > (b.entry.last, b.project, b.number)
        }
    }

    static func sampleCalls(now: Date, key: String) -> [LocalUsageEvent] {
        let studio = key == "claude/example-claude"
        var events = [LocalUsageEvent]()
        for minute in 0..<30 {
            let count = studio && minute >= 20 ? 4 : 1
            for n in 0..<count {
                let lab = key.hasSuffix("-lab")
                let base = studio ? 112000 : lab && minute < 15 ? 105000 : 23000
                let tokens = Int64(base + (minute * 31713) % 18000)
                events.append(LocalUsageEvent(id: "sample-\(minute)-\(n)",
                    date: now.addingTimeInterval(Double((minute - 30) * 60 + 10 + n)),
                    model: studio ? "Sample Pro" : "Sample Fast",
                    tokens: .init(input: tokens / 8, output: 310, cacheRead: tokens * 7 / 8),
                    reportedDollars: Double(tokens) / 400_000))
            }
        }
        return events
    }

    static func example(now: Date, members: [String: String]) -> Self {
        var usage = SessionUsage(available: true)
        for (i, key) in members.keys.sorted().enumerated() where OrcaPreflight.services.contains(members[key] ?? "") {
            let ref = SessionUsage.sampleReference(key, index: i)
            for event in sampleCalls(now: now, key: key) {
                usage.recordRecent(ref, member: key, event: event, cost: event.reportedDollars, now: now)
            }
        }
        usage.inputs.finish(end: now, incomplete: [])
        return Self(at: now, report: usage, incomplete: [])
    }
}
