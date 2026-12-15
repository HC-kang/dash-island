import Foundation

/// One independent plan per folder. Each lane is a new task, not a unit of
/// interchangeable capacity. Percentages never move between accounts.
struct TaskAllocation {
    typealias Row = StatusExport.Account
    enum Evidence: Int { case limits, replay, pace, both }
    enum Hold: Equatable {
        case refresh, duplicate, excluded, full(Date), reset(Date), risk(Date?), shared
    }
    struct Pick {
        let row: Row
        let window: StatusExport.Window
        let evidence: Evidence
        let margin: QuotaReplay.Margin?
        let until: Date?
        let active: Bool
        let preservesFable: Bool
        let reset: Date
        var opportunity: ResetOpportunity? = nil

        func valid(at now: Date, generated: Date, minutes: Int) -> Bool {
            let end = now.addingTimeInterval(Double(minutes) * 60)
            return WorkForecast.durations.contains(minutes) && row.current(at: now, generated: generated) &&
                reset > end && (until ?? .distantFuture) > end
        }
    }
    struct Expiry {
        let row: Row
        let pass: ResetPass
    }
    struct Lane: Identifiable {
        let vendor: String
        let fable: Bool
        let pick: Pick?
        let hold: Hold?
        var expiry: Expiry? = nil
        var suggested: Bool { pick.map { $0.evidence != .limits } ?? false }
        var id: String { vendor + (fable ? "/Fable" : "") }
    }
    struct Section: Identifiable {
        let id: String
        let folder: UUID?
        let lanes: [Lane]
        var supported: Int { lanes.filter(\.suggested).count }

        // Keep provider order within each tier. Never compare percentages across services.
        var displayLanes: [Lane] {
            lanes.filter(\.suggested) + lanes.filter { !$0.suggested && $0.hold != .refresh }
        }
    }
    let sections: [Section]

    private struct Pool {
        var choices = [Pick]()
        var holds = [Hold]()
        var expiring = [Expiry]()
        var expiry: Expiry? {
            guard case .full(let date) = fallback else { return nil }
            return expiring.filter { ($0.pass.expiry ?? .distantFuture) < date }
                .min { ($0.pass.expiry ?? .distantFuture) < ($1.pass.expiry ?? .distantFuture) }
        }
        var fallback: Hold {
            if !choices.isEmpty { return .shared }
            if let first = holds.compactMap({ h -> Date? in
                switch h { case .full(let date), .reset(let date): return date; default: return nil }
            }).min() {
                return holds.contains(.reset(first)) ? .reset(first) : .full(first)
            }
            if let risk = holds.first(where: { if case .risk = $0 { return true }; return false }) { return risk }
            if holds.contains(.refresh) { return .refresh }
            return holds.contains(.duplicate) ? .duplicate : .excluded
        }
    }

    init(rows: [Row], book: DashboardBook, now: Date, generated: Date, minutes: Int,
         history: [String: QuotaHistory], matched: Set<String>, session: DashboardSession = .init(),
         excluded: Set<String> = [], preferFable: Set<String> = [], example: Bool = false) {
        func pool(_ members: [Row], fable: Bool) -> Pool {
            var pool = Pool()
            let end = now.addingTimeInterval(Double(minutes) * 60)
            for row in members {
                if excluded.contains(row.dashboardID) { pool.holds.append(.excluded); continue }
                guard example || matched.contains(row.dashboardID) else { pool.holds.append(.refresh); continue }
                if row.uniqueLogin == false { pool.holds.append(.duplicate); continue }
                // Antigravity has model-specific windows, never a common pool.
                let targets = row.vendor == "agy" ? row.windows.map(\.label) : [fable ? "Fable" : row.displayPeriod("")]
                if targets.isEmpty { pool.holds.append(.refresh) }
                for label in targets {
                    let fresh = row.current(at: now, generated: generated)
                    let (state, full) = row.dashboardState(label: label, current: fresh, now: now)
                    if state == .full, let date = full.compactMap(\.resetAt).max() {
                        let relevant = row.workWindows(label)
                        if (example || row.uniqueLogin == true), row.missingPair == nil,
                           relevant.contains(where: { $0.label == label }),
                           Set(relevant.map(\.label)).count == relevant.count,
                           relevant.allSatisfy({ $0.cached != true && $0.blocked != true && ($0.resetAt ?? .distantPast) > now }),
                           let pass = ResetOpportunity.expiringPass(row, book: book, labels: Set(full.map(\.label)),
                                                                   now: now, reset: date) {
                            pool.expiring.append(Expiry(row: row, pass: pass))
                        }
                        pool.holds.append(.full(date)); continue
                    }
                    let windows = row.workWindows(label)
                    guard state == .ready, WorkForecast.durations.contains(minutes),
                          let target = windows.first(where: { $0.label == label }),
                          let reset = windows.compactMap(\.resetAt).min() else {
                        pool.holds.append(.refresh); continue
                    }
                    guard reset > end else { pool.holds.append(.reset(reset)); continue }
                    let log = history[row.dashboardID]
                    let fit = TaskFit.assess(row, label: label, now: now, minutes: minutes,
                                             history: log, session: session, example: example)
                    let until: Date?
                    switch fit {
                    case .interruption(_, let out): pool.holds.append(.risk(out)); continue
                    case .checkReset(let date): pool.holds.append(.reset(date)); continue
                    case .likely(_, let date): until = date
                    case .unknown: until = nil
                    }
                    var margin: QuotaReplay.Margin?
                    let replay = QuotaReplay.assess(row, label: label, minutes: minutes, now: now,
                                                    generated: generated, history: log, example: example)
                    if case .measured(let value) = replay {
                        guard value.remaining > 0 else { pool.holds.append(.risk(nil)); continue }
                        margin = value
                    }
                    let evidence: Evidence = until != nil ? (margin == nil ? .pace : .both) : (margin == nil ? .limits : .replay)
                    let spent = row.vendor == "claude" && !fable &&
                        row.dashboardState(label: "Fable", current: fresh, now: now).1.contains { $0.label == "Fable" }
                    let active = !DialActivity.quietPeer(verified: row.verifiedCallAt, call: row.recentCallAt,
                                                         increase: row.lastIncreaseAt, at: now)
                    let opportunity = ResetOpportunity.assess(row, label: label, history: log, minutes: minutes,
                        now: now, until: until, margin: margin, active: active, example: example)
                    pool.choices.append(Pick(row: row, window: target, evidence: evidence, margin: margin,
                                             until: until, active: active, preservesFable: spent, reset: reset, opportunity: opportunity))
                }
            }
            pool.choices.sort { a,b in
                if (a.evidence == .limits) != (b.evidence == .limits) { return b.evidence == .limits }
                if a.active != b.active { return !a.active }
                if a.preservesFable != b.preservesFable { return a.preservesFable }
                let aFirst = a.opportunity?.repeated == true, bFirst = b.opportunity?.repeated == true
                if aFirst != bFirst { return aFirst }
                if a.evidence != b.evidence { return a.evidence.rawValue > b.evidence.rawValue }
                return a.reset < b.reset
            }
            return pool
        }
        let folders = Set(book.folders.map(\.id))
        func group(_ row: Row) -> String {
            guard let id = book.profile(row).folder, folders.contains(id) else { return row.dashboardID }
            return id.uuidString
        }
        let groups = Dictionary(grouping: rows, by: group)
        let order = book.folders.map { $0.id.uuidString } + rows.filter { group($0) == $0.dashboardID }.map(\.dashboardID)
        var seen = Set<String>()
        var result = [Section]()
        for key in order where seen.insert(key).inserted {
            guard let members = groups[key] else { continue }
            var lanes = [Lane]()
            for vendor in UsageOverview.services {
                let peers = members.filter { $0.vendor == vendor }
                guard !peers.isEmpty else { continue }
                let general = pool(peers, fable: false)
                var first = general.choices.first
                var special: Lane?
                if vendor == "claude", peers.contains(where: { $0.windows.contains { $0.label == "Fable" } }) {
                    let model = pool(peers, fable: true)
                    // Enumerate the small bipartite match, rather than spending the
                    // only Fable slot on ordinary work. Never double-book a login.
                    var second: Pick?
                    var best = Int.max
                    for (i, a) in general.choices.enumerated() where a.evidence != .limits {
                        for (j, b) in model.choices.enumerated() where b.evidence != .limits {
                            guard a.row.dashboardID != b.row.dashboardID,
                                  example || (a.row.uniqueLogin == true && b.row.uniqueLogin == true),
                                  i + j < best else { continue }
                            first = a
                            second = b
                            best = i + j
                        }
                    }
                    if second == nil, let candidate = model.choices.first {
                        let separate = candidate.row.dashboardID != first?.row.dashboardID &&
                            (example || (first?.row.uniqueLogin == true && candidate.row.uniqueLogin == true))
                        if separate {
                            second = candidate
                        } else if first == nil || preferFable.contains(key) {
                            first = nil
                            second = candidate
                        }
                    }
                    special = Lane(vendor: vendor, fable: true, pick: second, hold: second == nil ? model.fallback : nil, expiry: second == nil ? model.expiry : nil)
                }
                lanes.append(Lane(vendor: vendor, fable: false, pick: first, hold: first == nil ? general.fallback : nil, expiry: first == nil ? general.expiry : nil))
                if let special { lanes.append(special) }
            }
            result.append(Section(id: key, folder: UUID(uuidString: key), lanes: lanes))
        }
        // Put actionable groups above sections waiting for their first readings.
        sections = result.sorted { $0.supported > $1.supported }
    }
}
