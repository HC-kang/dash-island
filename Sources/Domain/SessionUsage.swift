import Foundation

/// Reference numbers only live for one scan. A session spanning several logins
/// has one row per verified member. Never merge by display name.
struct SessionUsage: Sendable {
    typealias Bin = DashboardActivity.Bin
    struct Reference: Hashable, Sendable {
        let session: Int
        let directory: Int
        let project: String
    }
    struct Key: Hashable, Sendable {
        let ref: Reference
        let member: String
    }
    struct Entry: Identifiable, Sendable {
        let id: Key
        var last: Date
        var amount = Bin()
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
    private(set) var entries = [Key: Entry]()
    private(set) var missing = [String: Set<Int>]()
    private(set) var linked = Bin()
    private(set) var unlinked = Bin()

    mutating func record(_ ref: Reference?, member: String, event: LocalUsageEvent, cost: Double?, index: Int) {
        let bin = Bin(tokens: event.tokens.total, usd: cost, unpriced: cost == nil)
        guard let key = ref.map({ Key(ref: $0, member: member) }),
              entries.count < 1024 || entries[key] != nil else {
            missing[member, default: []].insert(index)
            unlinked.merge(bin)
            return
        }
        linked.merge(bin)
        entries[key, default: Entry(id: key, last: event.date)].add(bin, model: event.model, date: event.date, index: index)
    }

    mutating func unmatched(_ bin: Bin) { unlinked.merge(bin) }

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

    static func example(_ data: GroupActivity, members: [String: String]) -> Self {
        var report = Self(available: true)
        for (i, member) in members.keys.sorted().enumerated() {
            guard let activity = data.accounts[member] else { continue }
            guard members[member] == "codex" || members[member] == "claude" else {
                report.unmatched(activity.total); continue
            }
            let directory = i % 2
            let ref = Reference(session: i, directory: directory, project: directory == 0 ? "Aurora" : "Canvas")
            let key = Key(ref: ref, member: member)
            var entry = Entry(id: key, last: data.at.addingTimeInterval(-Double(i + 1) * 60))
            entry.amount = activity.total
            entry.models = activity.models.mapValues { $0.total.amount }
            entry.bins = Dictionary(uniqueKeysWithValues: activity.bins.enumerated().map { ($0.offset, $0.element) })
            report.entries[key] = entry
            report.linked.merge(entry.amount)
        }
        return report
    }
}

private extension SessionUsage.Entry {
    mutating func add(_ bin: DashboardActivity.Bin, model: String, date: Date, index: Int) {
        let name = model.utf8.count <= 160 && (models.count < 32 || models[model] != nil) ? model : ""
        amount.merge(bin)
        models[name, default: .init()].merge(bin)
        bins[index, default: .init()].merge(bin)
        last = max(last, date)
    }
}
