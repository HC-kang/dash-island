import Foundation
import SQLite3

enum RecentWorkSuite {
    static func run() -> Int {
        var failures = 0
        let now = Date(timeIntervalSince1970: 5000)
        let ref = SessionUsage.Reference(session: 1, directory: 2, project: "=demo", providerSession: UUID())
        func event(_ age: Double, _ tokens: Int64 = 100_000) -> LocalUsageEvent {
            .init(id: "private-event", date: now.addingTimeInterval(-age), model: "private-model", tokens: .init(input: tokens))
        }
        func work(_ report: SessionUsage) -> RecentWork { .init(at: now, report: report, incomplete: []) }
        failures += check("recent sign-in cannot establish a full comparison baseline") {
            try assertTrue(!RecentWork.hasBothWindows(since: now.addingTimeInterval(-18 * 60), now: now))
            try assertTrue(!RecentWork.hasBothWindows(since: now.addingTimeInterval(-1799), now: now))
            try assertTrue(RecentWork.hasBothWindows(since: now.addingTimeInterval(-1800), now: now))
        }
        failures += check("rolling sessions count each boundary once and exclude future or expired calls") {
            var report = SessionUsage(available: true)
            for age in [-1, 0, 900, 901, 1800, 1801] {
                report.recordRecent(ref, member: "a", event: event(Double(age)), cost: 1, now: now)
            }
            let item = work(report).ranked(money: false).first
            try assertEqual(item?.entry.calls, 2)
            try assertEqual(item?.previous?.records, 2)
            try assertEqual(item?.entry.bins[0]?.tokens, 100_000)
            try assertEqual(item?.entry.bins[14]?.tokens, 100_000)
            try assertTrue(item?.active == true && item?.driver == nil)
        }
        failures += check("detect volume vs per-call change, require complete evidence for each login and unit") {
            var report = SessionUsage(available: true)
            for _ in 0..<3 {
                for member in ["a","b"] {
                    report.recordRecent(ref, member: member, event: event(910), cost: 0.5, now: now)
                }
                report.recordRecent(ref, member: "a", event: event(1, 200_000), cost: 1, now: now)
                report.recordRecent(ref, member: "b", event: event(180), cost: 0.5, now: now)
                report.recordRecent(ref, member: "b", event: event(200), cost: 0.5, now: now)
            }
            let items = work(report).ranked(money: true)
            try assertEqual(items.count, 2)
            try assertEqual(items.first?.driver?.calls, false)
            try assertEqual(items.last?.driver?.calls, true)
            try assertEqual(items.last?.active, false)
            report.recordRecent(ref, member: "a", event: event(0), cost: nil, now: now)
            report.recordRecent(nil, member: "b", event: event(1200), cost: 1, now: now)
            try assertTrue(work(report).ranked(money: true).allSatisfy { !$0.surge })
            try assertEqual(work(report).ranked(money: false).filter(\.surge).map(\.id.member), ["a"])
            try assertTrue(RecentWork(at: now, report: report, incomplete: ["a"]).ranked(money: false).allSatisfy { !$0.surge })
            report.recordRecent(nil, member: "a", event: event(0), cost: nil, now: now)
            try assertTrue(work(report).ranked(money: false).allSatisfy { !$0.surge })
        }
        failures += check("a new account, a single large call and tiny changes cannot establish a surge") {
            var report = SessionUsage(available: true)
            for _ in 0..<3 {
                report.recordRecent(ref, member: "a", event: event(920, 1), cost: 0.01, now: now)
                report.recordRecent(ref, member: "b", event: event(1), cost: 10, now: now)
            }
            report.recordRecent(ref, member: "a", event: event(0, 5), cost: 0.1, now: now)
            try assertTrue(work(report).ranked(money: false).allSatisfy { !$0.surge })
            for _ in 0..<2 { report.recordRecent(ref, member: "a", event: event(1, 5), cost: 0.1, now: now) }
            for money in [true,false] { try assertTrue(work(report).ranked(money: money).allSatisfy { !$0.surge }) }
        }
        failures += check("project CSV escapes folders, counts a session once across accounts and preserves partial amounts") {
            var report = SessionUsage(available: true)
            report.record(ref, member: "private-a", event: event(1), cost: nil, index: 0)
            report.record(ref, member: "private-b", event: event(2), cost: 1.25, index: 0)
            report.record(nil, member: "private-b", event: event(1, 37), cost: nil, index: 0)
            let data = GroupActivity(members: ["private-a":"claude"], readings: [:], at: now, range: .hour)
            let csv = String(decoding: report.csv(data: data, example: false), as: UTF8.self)
            try assertTrue(!csv.contains("private") && !csv.contains(ref.providerSession!.uuidString))
            try assertTrue(csv.contains("local,true,linked,\"'=demo\",1,2,200000,0,0,0,200000,1.25,partial"))
            try assertTrue(csv.contains(",unlinked,,,,,,,,37,,unpriced"))
        }
        failures += check("pinned project reports reconcile to every chart bin and export only its UTC time span") {
            let members = ["claude/example-claude":"claude","other":"grok"]
            for range in ChartRange.allCases {
                let readings = Dictionary(uniqueKeysWithValues: members.keys.map { ($0,DashboardActivity.example(now: now, range: range, key: $0)) })
                let data = GroupActivity(members: members, readings: readings, at: now, range: range)
                for i in data.combined.bins.indices {
                    let report = SessionUsage.example(data, members: members, interval: i)
                    try assertEqual(report.linked.tokens + report.unlinked.tokens, data.combined.bins[i].tokens)
                    try assertEqual(report.entries.values.first?.tokens.total ?? 0, report.linked.tokens)
                    let csv = String(decoding: report.csv(data: data, example: true, interval: i), as: UTF8.self)
                    let step = range.seconds / Double(range.bins)
                    let start = now.addingTimeInterval(-range.seconds + step * Double(i))
                    try assertTrue(csv.contains(start.ISO8601Format() + "," + start.addingTimeInterval(step).ISO8601Format() + ",example,"))
                }
            }
        }
        failures += check("Orca lookup requires a unique local session in both directions") {
            let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            var db: OpaquePointer?
            try assertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
            defer { sqlite3_close(db); try? FileManager.default.removeItem(at: file) }
            let a = UUID(), b = UUID()
            func sql(_ s: String) throws { try assertEqual(sqlite3_exec(db, s, nil, nil, nil), SQLITE_OK) }
            func find() -> UUID? { try? OrcaTerminal.identity(provider: "claude", session: a, database: file) }
            try sql("CREATE TABLE provider_links(agent,execution_host,wsl_distro,provider_session_id,orca_session_id)")
            try sql("INSERT INTO provider_links VALUES('claude','remote','','\(a)','\(UUID())')")
            try assertEqual(find(), nil)
            try sql("INSERT INTO provider_links VALUES('claude','local','','\(a.uuidString.lowercased())','\(b)')")
            try assertEqual(find(), b)
            try sql("INSERT INTO provider_links VALUES('claude','local','','\(UUID())','\(b)')")
            try assertEqual(find(), nil)
            // A -> X, A -> Y, B -> X. Y alone would pass a reverse-only filter.
            try sql("INSERT INTO provider_links VALUES('claude','local','','\(a)','\(UUID())')")
            try assertEqual(find(), nil)
            try sql("DELETE FROM provider_links")
            for _ in 0..<2 { try sql("INSERT INTO provider_links VALUES('claude','local','','\(a)','\(UUID())')") }
            try assertEqual(find(), nil)
        }
        failures += check("Orca lookup rejects ambiguous, stale, disconnected, remote or incomplete terminal matches") {
            let id = UUID(), handle = "term_" + UUID().uuidString
            var switches = [[String]]()
            func resolve(_ scenario: String) -> Bool {
                var reads = 0
                let result: Void? = try? OrcaTerminal.navigate(provider: "claude", lookup: {
                    scenario == "relinked" && reads > 0 ? UUID() : id
                }) { args in
                    var result: [String:Any]
                    if args.prefix(2) == ["agent","show"] {
                        reads += 1
                        let pane = scenario == "move" && reads > 1 ? "tab:other" : "tab:left"
                        let p = ["orcaSessionId":id.uuidString,"kind":"terminal","agent":"claude","hostId":"local","worktreeId":"tree","paneKey":pane]
                        result = ["orcaSessionId":id.uuidString,"kind":scenario == "chat" ? "chat" : "terminal","places":scenario == "duplicate" ? [p,p] : [p]]
                    } else if args.prefix(2) == ["terminal","switch"] {
                        switches.append(args)
                        result = ["focus":["navigated":scenario != "failed"]]
                    } else {
                        try assertTrue(args.prefix(2) == ["terminal","list"])
                        let t: [String:Any] = ["handle":scenario == "bad" ? "other" : handle,"tabId":"tab","leafId":"left","worktreeId":"tree",
                            "executionHostId":scenario == "remote" ? "elsewhere" : "local","connected":scenario != "closed",
                            "orphaned":scenario == "orphan","agentIdentity":scenario == "other" ? "codex" : "claude"]
                        result = ["truncated":scenario == "partial","terminals":scenario == "ambiguous" ? [t,t] : [t]]
                    }
                    return try JSONSerialization.data(withJSONObject: ["result":result])
                }
                return result != nil
            }
            for x in ["relinked","duplicate","move","remote","bad","closed","chat","orphan","other","ambiguous","partial"] {
                try assertTrue(!resolve(x))
            }
            try assertTrue(switches.isEmpty)
            try assertTrue(resolve("ok"))
            try assertEqual(switches, [["terminal","switch","--environment","local","--terminal",handle]])
            try assertTrue(!resolve("failed"))
        }
        return failures
    }
}
