import Foundation
import SQLite3

enum ImpactEvidenceSuite {
    @MainActor static func run() -> Int {
        var failures = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = """
            Invoice number DEMO-1
            Bill to
            test@acme.invalid
            Claude Max
            Dec 10 - Jan 10, 2027
            Amount paid $150.51 USD
            """
        let last = """
            Invoice number DEMO-2
            Bill to test@acme.invalid
            Claude Pro
            2027-01-10 - 2027-02-10
            Amount paid USD 25.00
            """
        func compare(_ a: String, _ b: String) throws -> PaidComparison { try PaidComparison(texts: [a,b], now: now) }
        failures += check("paid comparison orders adjacent periods, keeps signed cents and handles December") {
            let report = try compare(last, first)
            try assertEqual(report.change, -12551)
            try assertEqual(report.currency, "USD")
            try assertEqual(report.before.end, report.after.start)
            try assertTrue(!report.example)
            try assertEqual(PaidComparison.sample?.change, -5550)
            try assertTrue(PaidComparison.sample?.example == true)
            let more = try compare(first,last.replacingOccurrences(of: "25.00", with: "1,123.90"))
            try assertEqual(more.change, 97339)
            let krw = try compare(first.replacingOccurrences(of: "$150.51 USD", with: "₩15,000 KRW"),
                                  last.replacingOccurrences(of: "USD 25.00", with: "KRW 15,000"))
            try assertEqual(krw.change, 0)
            try assertEqual(krw.before.minor, 15000)
        }
        failures += check("payments with unknown scope, adjustments or mismatched owners do not establish a reduction") {
            for (a,b) in [("DEMO-2", "DEMO-1"), ("acme", "elsewhere"), ("USD","KRW"), ("USD",""),
                          ("25.00","-25.00"), ("25.00","0.00"), ("25.00","25.001"), ("25.00","2,5"),
                          ("2027-01-10","2027-01-11"), ("2027-02-10","2027-02-31"), ("2027-02-10","2028-01-10"),
                          ("Claude Pro","ChatGPT Plus"), ("Claude Pro","SuperGrok"), ("Claude Pro","Google AI Pro"),
                          ("Claude Pro","Claude Pro annual"), ("Bill to",""), ("Amount paid","Balance")] {
                try assertTrue((try? compare(first,last.replacingOccurrences(of:a,with:b))) == nil, a)
            }
            for suffix in ["Refund", "credit applied", "Prorated", "Amount paid USD 2", "Sample", "Claude Pro\nChatGPT Plus"] {
                try assertTrue((try? compare(first, last + "\n" + suffix)) == nil, suffix)
            }
            for extra in ["Bill to a@other.invalid", "Amount paid EUR 2", "Subscription ID sub_AAAA", "Claude Pro"] {
                try assertTrue((try? compare(first, last + "\n" + extra)) == nil)
            }
            for contact in ["Support: help@vendor.invalid", "Contact us\nhelp@vendor.invalid"] {
                let a = first.replacingOccurrences(of:"test@acme.invalid",with:"Alice\n" + contact)
                let b = last.replacingOccurrences(of:"test@acme.invalid",with:"Bob\n" + contact)
                try assertTrue((try? compare(a,b)) == nil)
            }
            let alice = first.replacingOccurrences(of: "test@acme.invalid", with: "Alice")
            let bob = last.replacingOccurrences(of: "test@acme.invalid", with: "Bob")
            let footer = "\nFor billing inquiries\nbilling@vendor.invalid"
            try assertTrue((try? compare(alice.replacingOccurrences(of: "Amount paid", with: footer + "\nAmount paid"),
                                         bob.replacingOccurrences(of: "Amount paid", with: footer + "\nAmount paid"))) == nil)
            try assertTrue((try? compare(first,first)) == nil)
            try assertTrue((try? PaidComparison(texts: [first,last],now:.distantPast)) == nil)
            try assertTrue((try? ReceiptReader.compare([], now: now)) == nil)
        }
        func account(_ provider: String) -> Account {
            Account(id: UUID(), vendorID: provider, label: "Fixture", credentialRef: UUID().uuidString,
                    sortIndex: 0, createdAt: Date(timeIntervalSince1970: 1_600_000_000), lastAuthenticatedAt: nil)
        }
        func audit(_ source: Account, _ target: Account) -> ContinuityCheck {
            ContinuityCheck(source: source, target: target, issued: now.addingTimeInterval(-1200),
                            delivered: now.addingTimeInterval(-1195), full: now.addingTimeInterval(-600), reset: now.addingTimeInterval(800))
        }
        failures += check("session continuity requires one active session, a new backup and separate successful calls") {
            let evidence = audit(account("codex"),account("codex"))
            let session = UUID()
            func call(_ role: ContinuityCheck.Role, _ offset: Double, _ key: UUID? = nil) -> ContinuityCheck.Call {
                .init(role: role, session: .codex(key ?? session), at: now.addingTimeInterval(offset), id: String(offset))
            }
            let a = call(.source,-1250), b = call(.target,-900), c = call(.target,-300)
            try assertEqual(evidence.evaluate([a,c,b]), .across)
            try assertEqual(evidence.evaluate([a,c,call(.target,-90)]), .after)
            for cases in [[a,b],[a,c],[b,c],[a,b,b,c],[a,b,call(.target,-460,UUID())],[a,b,c,call(.source,-1220,UUID())],
                          [a,b,c,call(.source,-800)],[a,b,c,call(.target,-1196)],[a,b,call(.target,1)]] {
                try assertTrue(evidence.evaluate(cases) == nil)
            }
        }
        failures += check("read-only captured calls join Codex and Claude on direct session keys, rejecting duplicate identities and late logins") {
            let fm = FileManager.default
            for vendor in ["claude","codex"] {
                let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
                let folder = root.appendingPathComponent("tracking")
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: root) }
                let a = account(vendor), b = account(vendor)
                func match(_ row: Account, _ identity: String) throws {
                    let home = root.appendingPathComponent("accounts").appendingPathComponent(row.credentialRef)
                    try fm.createDirectory(at: home, withIntermediateDirectories: true)
                    try DashboardActivity.match(row,identity).write(to: home.appendingPathComponent("usage-match"))
                }
                try match(a,"a")
                try match(b,"b")
                let id = UUID()
                var db: OpaquePointer?
                try assertEqual(sqlite3_open(folder.appendingPathComponent("account-usage.sqlite").path, &db), SQLITE_OK)
                defer { sqlite3_close(db) }
                func sql(_ text: String) throws { try assertEqual(sqlite3_exec(db, text, nil, nil, nil), SQLITE_OK) }
                try sql("CREATE TABLE usage_events(provider TEXT,identity TEXT,event_id TEXT,timestamp REAL,model TEXT,input INTEGER,output INTEGER,cache_write INTEGER,cache_read INTEGER,dollars REAL)")
                try sql("CREATE TABLE claude_sessions(identity TEXT,event_id TEXT,digest BLOB)")
                for (i,offset) in [1250,900,300].enumerated() {
                    let owner = i == 0 ? "a" : "b"
                    let key = vendor == "claude" ? "request-\(i)" : "\(id):\(i+1)"
                    try sql("INSERT INTO usage_events VALUES('\(vendor)','\(owner)','\(key)',\(1800000000-offset),'model',5,6,0,0,NULL)")
                    if vendor == "claude" { try sql("INSERT INTO claude_sessions VALUES('\(owner)','\(key)',x'\(String(repeating:"ab",count:32))')") }
                }
                try assertEqual(audit(a,b).read(root:root,now:now), .across)
                try assertTrue(audit(a,b).read(root:root,now:now.addingTimeInterval(-5)) == nil)
                var renewed = b
                renewed.lastAuthenticatedAt = now.addingTimeInterval(-710)
                try assertTrue(audit(a,renewed).read(root:root,now:now) == nil)
                try match(b,"a")
                try assertTrue(audit(a,b).read(root:root,now:now) == nil)
                try match(b,"b")
                try sql("UPDATE usage_events SET output=0 WHERE timestamp=1799999700")
                try assertTrue(audit(a,b).read(root:root,now:now) == nil)
            }
        }
        failures += check("feedback is optional, reversible and limited to delivered alerts before a full observation") {
            let name = "Impact-" + UUID().uuidString
            let prefs = UserDefaults(suiteName:name)!
            defer { prefs.removePersistentDomain(forName:name) }
            let sent = Date().addingTimeInterval(-600)
            let rows = [WarningReceipt(id:"yes",sent:sent,early:false,state:.delivered,delivered:sent,full:Date()),
                        WarningReceipt(id:"unknown",sent:sent,early:true,state:.accepted,full:Date())]
            prefs.set(try JSONEncoder().encode(rows),forKey:"DashIsland.warningHistory")
            let h = WarningHistory(defaults:prefs)
            h.report("unknown", .helped)
            h.report("yes", .interrupted)
            try assertEqual(WarningHistory(defaults:prefs).records.map(\.feedback),[.interrupted,nil])
            h.report("yes",nil)
            try assertEqual(h.records,rows)
        }
        return failures
    }
}
