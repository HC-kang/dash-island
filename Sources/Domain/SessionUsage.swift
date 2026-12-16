import Foundation

/// Reference numbers only live for one scan. A session spanning several logins
/// has one row per verified member. Never merge by display name.
struct SessionUsage: Sendable {
    typealias Bin = DashboardActivity.Bin
    struct Reference: Hashable, Sendable {
        let session: Int
        let directory: Int
        let project: String
        // In-memory lookup for an explicit navigation request only.
        var providerSession: UUID? = nil
    }
    struct Key: Hashable, Sendable {
        let ref: Reference
        let member: String
    }
    struct Entry: Identifiable, Sendable {
        let id: Key
        var last: Date
        var amount = Bin()
        var calls = 0
        var tokens = UsageTokens()
        var models = [String: Bin]()
        var bins = [Int: Bin]()

        func spike(money: Bool, missing: Set<Int> = []) -> Int? {
            // Require real volume on both sides, no partial price comparison.
            var best: (index: Int, delta: Double)?
            for (i, bin) in bins {
                guard !missing.contains(i), !missing.contains(i - 1), let prior = bins[i - 1], !money || !(prior.unpriced || bin.unpriced),
                      let a = prior.value(money), let b = bin.value(money), a > 0, b >= 2 * a, b - a >= (money ? 1 : 100_000),
                      b - a > (best?.delta ?? 0) else { continue }
                best = (i, b - a)
            }
            return best?.index
        }
    }
    struct Project: Identifiable {
        let id: Int
        let name: String
        let sessions: [Entry]
        let numbers: [Key: Int]
        let total: Bin
    }
    let available: Bool
    var inputs = InputReview()
    private(set) var coverage = SessionCoverage()
    private(set) var prior = [Key: UsageComposition]()
    private(set) var entries = [Key: Entry]()
    private(set) var missing = [String: Set<Int>]()
    private(set) var linked = Bin()
    private(set) var unlinked = Bin()

    // A disjoint pair of rolling 15-minute windows. Only direct matches
    // participate. Historical transcript scans are reserved for manual detail.
    mutating func recordRecent(_ ref: Reference?, member: String, event: LocalUsageEvent, cost: Double?, now: Date) {
        let age = now.timeIntervalSince(event.date)
        guard (0...RecentWork.lookback).contains(age) else { return }
        let start = now.addingTimeInterval(-RecentWork.lookback)
        if age > 900 {
            inputs.record(ref.map { Key(ref: $0, member: member) }, member: member, event: event, cost: cost, start: start, end: now)
            guard let ref else { missing[member, default: []].insert(-1); return }
            let key = Key(ref: ref, member: member)
            guard prior.count < 1024 || prior[key] != nil else { missing[member, default: []].insert(-1); return }
            prior[key, default: .init()].record(event.tokens, cost: cost)
        } else {
            record(ref, member: member, event: event, cost: cost, index: min(14, Int((900 - age) / 60)),
                   review: DateInterval(start: start, end: now))
        }
    }

    mutating func record(_ ref: Reference?, member: String, event: LocalUsageEvent, cost: Double?, index: Int,
                         review: DateInterval? = nil, tracking: (provider: String, origin: SessionCoverage.Origin, end: Date)? = nil) {
        let bin = Bin(tokens: event.tokens.total, usd: cost, unpriced: cost == nil)
        let key = ref.map { Key(ref: $0, member: member) }.flatMap { key in
            entries.count < 1024 || entries[key] != nil ? key : nil
        }
        if let tracking {
            coverage.record(provider: tracking.provider, origin: tracking.origin, event: event, through: tracking.end,
                            bin: bin, matched: ref != nil, included: key != nil)
        }
        if let review {
            inputs.record(key, member: member, event: event, cost: cost, start: review.start, end: review.end)
        }
        guard let key else {
            missing[member, default: []].insert(index)
            unlinked.merge(bin)
            return
        }
        linked.merge(bin)
        entries[key, default: Entry(id: key, last: event.date)].add(bin, event: event, index: index)
    }

    mutating func unmatched(_ bin: Bin) {
        unlinked.merge(bin)
        coverage.exclude(bin, for: .unsupported)
    }

    func projects(money: Bool) -> [Project] {
        let groups = Dictionary(grouping: entries.values) { $0.id.ref.directory }
        let names = Dictionary(grouping: groups.keys) { groups[$0]?.first?.id.ref.project ?? "" }
        return groups.compactMap { (id, values) -> Project? in
            guard let name = values.first?.id.ref.project else { return nil }
            let peers = (names[name] ?? []).sorted()
            let title = peers.count > 1 ? name + " (\((peers.firstIndex(of: id) ?? 0) + 1))" : name
            let total = values.reduce(into: Bin()) { $0.merge($1.amount) }
            let order = values.map(\.id).sorted { ($0.ref.session, $0.member) < ($1.ref.session, $1.member) }
            let numbers = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0 + 1) })
            return Project(id: id, name: title, sessions: values.sorted {
                ($0.amount.value(money) ?? -1, $0.last, $0.id.member) > ($1.amount.value(money) ?? -1, $1.last, $1.id.member)
            }, numbers: numbers, total: total)
        }.sorted {
            ($0.total.value(money) ?? -1, $0.name) > ($1.total.value(money) ?? -1, $1.name)
        }
    }

    static func sampleReference(_ member: String, index: Int) -> Reference {
        let lab = member.hasSuffix("-lab")
        return Reference(session: index, directory: lab ? 0 : 1, project: lab ? "Aurora" : "Canvas")
    }

    static func example(_ data: GroupActivity, members: [String: String], interval: Int? = nil) -> Self {
        var report = Self(available: true, inputs: InputReview(completedOnly: true))
        let scope = UsageAnalysis(data: data, rows: [], interval: interval, money: false)
        for (i, member) in members.keys.sorted().enumerated() {
            guard let activity = data.accounts[member] else { continue }
            if let interval, !activity.bins.indices.contains(interval) { continue }
            let amount = interval.map { activity.bins[$0] } ?? activity.total
            guard amount.hasData else { continue }
            guard members[member] == "codex" || members[member] == "claude" else {
                report.unmatched(amount); continue
            }
            if let provider = members[member] {
                for event in DashboardActivity.exampleEvents(now: data.at, range: data.range, key: member)
                    where event.date >= scope.start && (event.date < scope.end || event.date == data.at && scope.end == data.at) {
                    let older = provider == "claude" && data.at.timeIntervalSince(event.date) > 86400
                    report.coverage.record(provider: provider, origin: older ? .request : .session,
                                           event: event, through: scope.end,
                                           bin: Bin(tokens: event.tokens.total, usd: event.reportedDollars, unpriced: event.reportedDollars == nil),
                                           matched: true, included: true)
                }
            }
            let ref = sampleReference(member, index: i)
            let key = Key(ref: ref, member: member)
            for event in RecentWork.sampleCalls(now: data.at, key: member) {
                report.inputs.record(key, member: member, event: event, cost: event.reportedDollars,
                                     start: scope.start, end: scope.end)
            }
            let step = data.range.seconds / Double(data.range.bins)
            let last = interval ?? (data.range.bins - 1)
            let midpoint = data.at.addingTimeInterval((Double(last) + 0.5) * step - data.range.seconds)
            let end = data.at.addingTimeInterval((Double(last) + 1) * step - data.range.seconds)
            let latest = RecentWork.sampleCalls(now: data.at, key: member).last { $0.date < end }?.date
            var entry = Entry(id: key, last: latest ?? midpoint)
            entry.amount = amount
            for (model, series) in activity.models {
                guard let volume = interval.map({ series.bins[$0] }) ?? series.total else { continue }
                entry.calls += volume.records
                entry.tokens = entry.tokens + volume.tokens
                entry.models[model] = volume.amount
            }
            for i in activity.bins.indices where interval == nil || interval == i { entry.bins[i] = activity.bins[i] }
            report.entries[key] = entry
            report.linked.merge(entry.amount)
        }
        report.inputs.finish(end: scope.end, incomplete: [])
        return report
    }
}

private extension SessionUsage.Entry {
    mutating func add(_ bin: DashboardActivity.Bin, event: LocalUsageEvent, index: Int) {
        let model = event.model
        calls += 1
        tokens = tokens + event.tokens
        let name = model.utf8.count <= 160 && (models.count < 32 || models[model] != nil) ? model : ""
        amount.merge(bin)
        models[name, default: .init()].merge(bin)
        bins[index, default: .init()].merge(bin)
        last = max(last, event.date)
    }
}

extension SessionUsage {
    /// One line per folder. Unassigned usage stays visible so adding the
    /// reported tokens and known costs reproduces this exact snapshot.
    func csv(data: GroupActivity, example: Bool, interval: Int? = nil) -> Data {
        let scope = UsageAnalysis(data: data, rows: [], interval: interval, money: false)
        let prefix = [scope.start.ISO8601Format(), scope.end.ISO8601Format(), example ? "example" : "local", data.partial ? "true" : "false"]
        var output = "\u{feff}start_utc,end_utc,source,partial,assignment,project,sessions,calls,input,output,cache_write,cache_read,total_tokens,api_equivalent_usd,price_coverage\r\n"
        func row(_ project: Project?, _ amount: Bin) {
            var fields = prefix
            if let project {
                let tokens = project.sessions.reduce(UsageTokens()) { $0 + $1.tokens }
                let calls = project.sessions.reduce(0) { $0 + $1.calls }
                fields += ["linked", UsageAnalysis.csvField(project.name),
                           String(Set(project.sessions.map { $0.id.ref.session }).count), String(calls),
                           String(tokens.input), String(tokens.output), String(tokens.cacheWrite), String(tokens.cacheRead)]
            } else {
                fields += ["unlinked", "", "", "", "", "", "", ""]
            }
            let coverage = amount.usd == nil ? "unpriced" : amount.unpriced ? "partial" : "complete"
            fields += [String(amount.tokens), amount.usd.map { String($0) } ?? "", coverage]
            output += fields.joined(separator: ",") + "\r\n"
        }
        for project in projects(money: false) { row(project, project.total) }
        if unlinked.hasData { row(nil, unlinked) }
        return Data(output.utf8)
    }
}
