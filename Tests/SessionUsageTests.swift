import Foundation
import CryptoKit
import SQLite3

enum SessionUsageSuite {
    static func run() -> Int {
        var failures = 0
        failures += check("token coverage reserves zero and full percentages for exact endpoints") {
            func share(_ linked: Int64, _ unlinked: Int64) -> String? {
                SessionCoverage.tokenShare(linked: linked, unlinked: unlinked, locale: Locale(identifier: "en_US"))
            }
            try assertEqual(share(0, 0), nil)
            try assertEqual(share(0, 1), "0%")
            try assertEqual(share(1, 9999), "<0.1%")
            try assertEqual(share(1, 2), "33.3%")
            try assertEqual(share(9999, 1), ">99.9%")
            try assertEqual(share(1, 0), "100%")
        }
        failures += check("local Orca index joins only scoped, unambiguous ids in permitted files") {
            let fm = FileManager.default
            let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            let root = base.appendingPathComponent("projects")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: base) }
            let file = base.appendingPathComponent("index.sqlite")
            let a = UUID(), b = UUID(), c = UUID(), d = UUID()
            var db: OpaquePointer?
            try assertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            func sql(_ text: String) throws { try assertEqual(sqlite3_exec(db, text, nil, nil, nil), SQLITE_OK) }
            try sql("CREATE TABLE sessions(agent, session_id, cwd, file_path, updated_at)")
            for (vendor, id, path) in [("codex", a, "/one/demo"), ("codex", c, "/two/demo"), ("codex", c, "/else"),
                                       ("claude", a, "/two/demo"), ("claude", b, "/other"), ("claude", d, "/else")] {
                let log = (id == d ? base : root).appendingPathComponent(id.uuidString + ".jsonl")
                try sql("INSERT INTO sessions VALUES('\(vendor)','\(id)','\(path)','\(log.path)', datetime('now'))")
                if vendor == "claude" {
                    let lines = ["shared", id.uuidString].map {
                        "{\"type\":\"assistant\",\"sessionId\":\"\(id)\",\"requestId\":\"\($0)\"}\n"
                    }.joined()
                    try (lines + "{\"type\":\"user\",\"sessionId\":\"\(id)\",\"requestId\":\"user\"}\n{").write(to: log, atomically: true, encoding: .utf8)
                }
            }
            let index = OrcaSessionIndex.load(database: file, claudeRoot: root, since: Date().addingTimeInterval(-3600), enabled: ["codex","claude"])
            let one = index.resolve("codex", event: "\(a):1000")
            let digest = Data(SHA256.hash(data: Data(("claude-session-v1:" + a.uuidString.lowercased()).utf8)))
            let direct = index.resolve("claude", event: "no-transcript", digest: digest)
            try assertTrue(direct != nil && !index.checkedLogs)
            try assertEqual(index.resolve("claude", event: a.uuidString, digest: Data()), nil)
            try assertEqual(index.resolve("claude", event: a.uuidString, digest: Data(repeating: 1, count: 32)), nil)
            try assertEqual(index.resolve("claude", event: "\(a):51"), direct)
            try assertTrue(!index.checkedLogs)
            try assertEqual(index.resolve("claude", event: a.uuidString, allowLogs: false), nil)
            try assertTrue(!index.checkedLogs)
            try assertEqual(direct?.providerSession, a)
            let two = index.resolve("claude", event: a.uuidString)
            try assertTrue(index.checkedLogs && two == direct)
            try assertTrue(index.available && one != nil && two != nil && one?.directory != two?.directory)
            try assertEqual(index.resolve("claude", event: "\(a):51"), two)
            try assertEqual(index.resolve("codex", event: "\(a):"), nil)
            try assertEqual(index.resolve("codex", event: "\(a):2026-01-01T12:00:00.000Z"), one)
            try assertEqual(index.resolve("codex", event: "\(a):not-a-time"), nil)
            try assertEqual(index.resolve("codex", event: "\(c):20"), nil)
            try assertEqual(index.resolve("claude", event: "user"), nil)
            try assertEqual(index.resolve("claude", event: d.uuidString), nil)
            try assertEqual(index.resolve("claude", event: "shared"), nil)
            try assertEqual(index.resolve("agy", event: "\(a):51"), nil)
            let missing = OrcaSessionIndex.load(database: base.appendingPathComponent("missing"), claudeRoot: root, since: Date(), enabled:["codex"])
            try assertTrue(!missing.available && !fm.fileExists(atPath: base.appendingPathComponent("missing").path))
        }
        failures += check("v4 session lookup isolates identities, preserves missing links and reads old databases") {
            let fm = FileManager.default
            let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: base, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: base) }
            var db: OpaquePointer?
            try assertEqual(sqlite3_open(base.appendingPathComponent("account-usage.sqlite").path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            func sql(_ text: String) throws { try assertEqual(sqlite3_exec(db, text, nil, nil, nil), SQLITE_OK) }
            try sql("""
                CREATE TABLE usage_events(provider,identity,event_id,timestamp,model,input,output,cache_write,cache_read,dollars);
                INSERT INTO usage_events VALUES ('claude','a','same',100,'m',1,2,0,0,1);
                INSERT INTO usage_events VALUES ('claude','b','same',100,'m',1,2,0,0,1);
                INSERT INTO usage_events VALUES ('claude','c','same',100,'m',1,2,0,0,1);
                INSERT INTO usage_events VALUES ('codex','a','same',100,'m',1,2,0,0,1);
                """)
            func read(_ provider: String, sessions: Bool = true) throws -> [String: Data] {
                var result = [String: Data]()
                var count: Int64 = 0
                let notice = AccountUsageReader.scan(provider: provider, directory: base, start: .init(timeIntervalSince1970: 1),
                        now: Date(), includeID: true, includeSessions: sessions) { key, event, digest in
                    count += event.tokens.total
                    result[key] = digest
                }
                try assertTrue(notice == nil)
                try assertEqual(count, provider == "claude" ? 9 : 3)
                return result
            }
            try assertTrue(try read("claude").isEmpty)
            try sql("""
                CREATE TABLE claude_sessions(identity,event_id,digest BLOB,PRIMARY KEY(identity,event_id)) WITHOUT ROWID;
                INSERT INTO claude_sessions VALUES ('a','same',zeroblob(32));
                INSERT INTO claude_sessions VALUES ('b','same',X'');
                """)
            let links = try read("claude")
            try assertEqual(links, ["a": Data(repeating: 0, count: 32), "b": Data()])
            try assertTrue(try read("codex").isEmpty)
            try assertTrue(try read("claude", sessions: false).isEmpty)
        }
        failures += check("sessions keep distinct members and directories, preserve unpriced usage and skip gaps") {
            var report = SessionUsage(available: true)
            let a = SessionUsage.Reference(session: 1, directory: 1, project: "demo")
            let b = SessionUsage.Reference(session: 2, directory: 2, project: "demo")
            func add(_ ref: SessionUsage.Reference?, _ member: String, _ i: Int, _ n: Int64, _ cost: Double?) {
                report.record(ref, member: member, event: .init(id: "", date: Date(), model: "m", tokens: .init(input: n)), cost: cost, index: i)
            }
            add(a,"a",0,1_000,1)
            add(a,"a",1,150_000,nil)
            add(a,"a",3,500_000,10)
            add(a,"b",1,10,1)
            add(b,"a",1,20,1)
            add(nil,"a",1,30,2)
            let projects = report.projects(money:false)
            try assertEqual(Set(projects.map(\.name)).count, 2)
            try assertEqual(projects[0].sessions.count, 2)
            try assertTrue(projects[0].total.unpriced)
            try assertEqual(projects[0].sessions[0].spike(money:false), 1)
            try assertEqual(projects[0].sessions[0].spike(money:true), nil)
            try assertEqual(report.linked.tokens + report.unlinked.tokens, 651_060)
            try assertEqual(report.unlinked.usd, 2)
            let entry = projects[0].sessions[0]
            try assertEqual(entry.spike(money: false, missing: report.missing["a"] ?? []), nil)
            try assertEqual(entry.spike(money: false, missing: [0]), nil)
            try assertEqual(entry.spike(money: false, missing: [3]), 1)
        }
        failures += check("legacy matching spends the candidate budget on the selected period, retaining direct matches") {
            let fm = FileManager.default
            let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: base, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: base) }
            let file = base.appendingPathComponent("index.sqlite")
            let old = UUID(), current = UUID()
            var db: OpaquePointer?
            try assertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            func sql(_ text: String) throws { try assertEqual(sqlite3_exec(db, text, nil, nil, nil), SQLITE_OK) }
            try sql("CREATE TABLE sessions(agent,session_id,cwd,file_path,created_at,updated_at); BEGIN")
            func insert(_ id: UUID, _ start: Int, _ end: Int) throws {
                let path = base.appendingPathComponent(id.uuidString + ".jsonl")
                try sql("INSERT INTO sessions VALUES('claude','\(id)','/demo','\(path.path)', datetime(\(start),'unixepoch'), datetime(\(end),'unixepoch'))")
            }
            try insert(old, 500, 1500)
            try insert(current, 4000, 4200)
            for _ in 0..<500 { try insert(UUID(), 3000, 3500) }
            try sql("COMMIT")
            let log = base.appendingPathComponent(old.uuidString + ".jsonl")
            try "{\"type\":\"assistant\",\"requestId\":\"old-request\",\"sessionId\":\"\(old)\"}\n"
                .write(to: log, atomically:true, encoding:.utf8)
            let range = Date(timeIntervalSince1970:1000)...Date(timeIntervalSince1970:1400)
            let index = OrcaSessionIndex.load(database:file, claudeRoot:base, since:.init(timeIntervalSince1970:0), enabled:["claude"])
            func lookup(_ request: String, _ digest: Data?, _ allow: Bool = true) -> (SessionUsage.Reference?, SessionCoverage.Origin) {
                index.match("claude",event:request,digest:digest,allowLogs:allow,legacyRange:range)
            }
            try assertEqual(lookup("old-request",nil,false).0,nil)
            try assertEqual(lookup("old-request",Data()).1,.conflict)
            try assertEqual(lookup("old-request",OrcaSessionIndex.sessionDigest(current)).0?.providerSession,current)
            try assertTrue(!index.checkedLogs)
            try assertEqual(lookup("old-request",nil).0?.providerSession,old)
            try assertTrue(index.checkedLogs)
            try assertEqual(lookup("mismatch",nil).0,nil)
            try assertEqual(lookup("old-request",Data(repeating:7,count:32)).0,nil)
        }
        failures += check("legacy owner guard checks hidden logins across time and reads the newest missing key first") {
            let fm = FileManager.default
            let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: base, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: base) }
            var db: OpaquePointer?
            try assertEqual(sqlite3_open(base.appendingPathComponent("account-usage.sqlite").path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            let sql = """
            CREATE TABLE usage_events(provider, identity, event_id, timestamp, model, input, output, cache_write, cache_read, dollars,
                                      PRIMARY KEY(provider,identity,event_id));
            INSERT INTO usage_events VALUES('claude','a','same',90,'m',0,1,0,0,NULL);
            INSERT INTO usage_events VALUES('claude','a','only',95,'m',0,1,0,0,NULL);
            INSERT INTO usage_events VALUES('claude','hidden','same',10,'m',0,1,0,0,NULL);
            INSERT INTO usage_events VALUES('codex','a','only',20,'m',0,1,0,0,NULL);
            """
            try assertEqual(sqlite3_exec(db,sql,nil,nil,nil),SQLITE_OK)
            var keys = [String]()
            var matches = [Bool]()
            let error = AccountUsageReader.scanWithOwnerCheck(provider:"claude",directory:base,
                start:.init(timeIntervalSince1970:80),now:.init(timeIntervalSince1970:100),
                includeID:true,includeSessions:true,newestFirst:true) { _,event,_,unique in
                keys.append(event.id)
                matches.append(unique())
            }
            try assertTrue(error == nil)
            try assertEqual(keys,["only","same"])
            try assertEqual(matches,[true,false])
        }
        failures += check("project coverage counts output calls separately from token assignment, including the last hour boundary") {
            let end = Date(timeIntervalSince1970: 1800000000)
            let project = SessionUsage.Reference(session: 1, directory: 1, project: "example")
            var report = SessionUsage(available: true)
            func add(_ origin: SessionCoverage.Origin, _ age: Double, match: Bool, output: Int64 = 1) {
                let event = LocalUsageEvent(id:"",date:end.addingTimeInterval(-age),model:"x",
                                            tokens:.init(input:10,output:output))
                report.record(match ? project : nil, member:"a",event:event,cost:1,index:0,
                              tracking:("claude",origin,end))
            }
            add(.session, 0, match:true)
            add(.session, 3600, match:false)
            add(.request, 3601, match:true)
            add(.request, 8700, match:false)
            add(.conflict, 8900, match:false)
            add(.missing, 10, match:false, output:0)
            report.unmatched(.init(tokens:90,usd:nil,unpriced:true))
            let detail = report.coverage
            let calls = detail.services["claude"]!
            try assertEqual([calls.direct,calls.total,calls.lastHourDirect,calls.lastHour],[2,5,2,2])
            try assertEqual(detail.recovered.tokens,11)
            try assertEqual(detail.excluded[.noRequestMatch]?.tokens,11)
            try assertEqual(detail.excluded[.noFolder]?.tokens,11)
            try assertEqual(detail.excluded[.conflict]?.tokens,11)
            try assertEqual(detail.excluded[.missing]?.tokens,10)
            try assertEqual(detail.excluded[.unsupported]?.tokens,90)
            try assertEqual(detail.excluded.values.map(\.tokens).reduce(0,+),report.unlinked.tokens)
            try assertEqual(detail.excluded.values.compactMap(\.usd).reduce(0,+),report.unlinked.usd)
            try assertEqual(report.linked.tokens,22)
        }
        return failures
    }
}
