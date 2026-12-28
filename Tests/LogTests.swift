import Foundation

enum LogSuite {
    static func run() -> Int {
        print("Log")
        var failures = 0

        failures += check("format: timestamp, letter, category, escaped newline") {
            let line = Log.format(.warn, "poll", "skip a=1\nb=2", at: Date(timeIntervalSince1970: 0))
            let pattern = #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}[+-]\d{4} W \[poll\] skip a=1⏎b=2$"#
            guard line.range(of: pattern, options: .regularExpression) != nil else {
                throw TestFailure(description: "bad line: \(line)")
            }
        }

        failures += check("level filter skips debug autoclosure at info") {
            let saved = Log.level
            defer { Log.level = saved }
            Log.level = .info
            var evaluated = false
            Log.poll.debug({ evaluated = true; return "x" }())
            try assertEqual(evaluated, false)
            Log.level = .debug
            Log.poll.debug({ evaluated = true; return "x" }())
            try assertEqual(evaluated, true)
        }

        failures += check("resolveLevel: env > defaults > info, unknown falls through") {
            let suite = TestDefaults(), defaults = suite.store
            defer { suite.remove() }
            try assertEqual(Log.resolveLevel(env: [:], defaults: defaults), .info)
            defaults.set("warn", forKey: "DashIsland.logLevel")
            try assertEqual(Log.resolveLevel(env: [:], defaults: defaults), .warn)
            try assertEqual(Log.resolveLevel(env: ["DASHISLAND_LOG": "debug"], defaults: defaults), .debug)
            try assertEqual(Log.resolveLevel(env: ["DASHISLAND_LOG": "loud"], defaults: defaults), .warn)
        }

        failures += checkInTempDir("rotation keeps .1….3 and restarts .log") { dir in
            let url = dir.appendingPathComponent("t.log")
            let file = LogFile(url: url, maxBytes: 100, keep: 3)!
            // 60-byte lines: a rotation after every 2nd line (after L1, L3, L5, L7, L9).
            for i in 0..<10 {
                file.append("L\(i)" + String(repeating: "x", count: 57))
            }
            func read(_ suffix: String) -> String? {
                try? String(contentsOf: URL(fileURLWithPath: url.path + suffix), encoding: .utf8)
            }
            try assertEqual(read(""), "")
            try assertEqual(read(".1")?.contains("L9"), true)
            try assertEqual(read(".3")?.contains("L4"), true)
            try assertEqual(read(".4"), nil)
        }

        failures += checkInTempDir("concurrent appends keep whole lines") { dir in
            let url = dir.appendingPathComponent("c.log")
            let file = LogFile(url: url, maxBytes: 10_000_000, keep: 3)!
            DispatchQueue.concurrentPerform(iterations: 8) { t in
                for i in 0..<200 { file.append("t=\(t) i=\(i) end") }
            }
            let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            try assertEqual(lines.count, 1600)
            try assertEqual(lines.allSatisfy { $0.hasPrefix("t=") && $0.hasSuffix(" end") }, true)
        }

        failures += checkInTempDir("rotation failure turns the sink off instead of growing") { dir in
            let url = dir.appendingPathComponent("r.log")
            let file = LogFile(url: url, maxBytes: 100, keep: 3)!
            // Read-only dir: the file stays writable but rename fails.
            try setMode(0o555, dir)
            for i in 0..<50 { file.append("L\(i)" + String(repeating: "x", count: 57)) }
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            guard size < 300 else { throw TestFailure(description: "log grew to \(size) bytes") }
        }

        failures += checkInTempDir("two writers on one file never overwrite each other") { dir in
            let url = dir.appendingPathComponent("two.log")
            let a = LogFile(url: url, maxBytes: 10_000_000, keep: 3)!
            let b = LogFile(url: url, maxBytes: 10_000_000, keep: 3)!
            for i in 0..<20 {
                a.append("a\(i)")
                b.append("b\(i)")
            }
            let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            try assertEqual(lines.count, 40)
        }

        failures += checkInTempDir("a writer follows the path after another writer rotates") { dir in
            let url = dir.appendingPathComponent("follow.log")
            let a = LogFile(url: url, maxBytes: 100, keep: 3)!
            let b = LogFile(url: url, maxBytes: 100, keep: 3)!
            let pad = String(repeating: "x", count: 57)
            a.append("A0" + pad)
            b.append("B0" + pad)  // 120 bytes: b rotates .log → .log.1
            a.append("A1" + pad)  // a must write the new .log, not the moved file
            let current = try String(contentsOf: url, encoding: .utf8)
            try assertTrue(current.contains("A1"), "A1 missing from .log: \(current)")
            let previous = try String(contentsOf: URL(fileURLWithPath: url.path + ".1"), encoding: .utf8)
            try assertTrue(previous.contains("A0") && previous.contains("B0"), "lost lines: \(previous)")
        }

        failures += checkInTempDir("sink failure is reported once, then the sink stays off") { dir in
            let url = dir.appendingPathComponent("off.log")
            nonisolated(unsafe) var reports: [String] = []
            let file = LogFile(url: url, maxBytes: 100, keep: 3, report: { reports.append($0) })!
            try setMode(0o555, dir)
            for i in 0..<10 { file.append("L\(i)" + String(repeating: "x", count: 57)) }
            try assertEqual(reports.count, 1)
            try assertTrue(reports[0].contains("sink off"), "got \(reports)")
        }

        failures += check("startFile on unwritable path leaves sink off") {
            Log.startFile(at: URL(fileURLWithPath: "/dev/null/nope/x.log"))
            try assertEqual(Log.fileURL, nil)
            Log.app.error("still no crash")
        }

        failures += check("redact and UUID.short") {
            try assertEqual(Log.redact(nil), "nil")
            try assertEqual(Log.redact("abcdefghij"), "abcdef…")
            try assertEqual(Log.redact("abc"), "…")
            try assertEqual(Log.redact("abcdef"), "…")
            let id = UUID(uuidString: "ABCDEF12-0000-0000-0000-000000000000")!
            try assertEqual(id.short, "ABCDEF12")
        }

        return failures
    }
}
