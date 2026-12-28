import Foundation

enum ClaudeActivitySuite {
    static func run() -> Int {
        print("ClaudeActivity")
        var failures = 0
        let fm = FileManager.default
        let host = fm.temporaryDirectory.appendingPathComponent("di-activity-nohost-\(UUID().uuidString)")

        /// The one project log of a managed config dir. No host home match needed:
        /// scoped logs are read first.
        func logFile(in dir: URL) -> URL { dir.appendingPathComponent("projects/p/s.jsonl") }
        func tokens(_ dir: URL, now: Date, cache: ClaudeActivity.LogCache) -> Int {
            ClaudeActivity.recentWeightedTokens(now: now, configDir: dir, hostHome: host, cache: cache)
        }
        func line(_ at: Date, output: Int) -> String {
            let stamp = ISO8601DateFormatter().string(from: at)
            return #"{"type":"assistant","timestamp":"\#(stamp)","message":{"usage":{"output_tokens":\#(output)}}}"# + "\n"
        }
        func append(_ text: String, to url: URL) throws {
            guard fm.fileExists(atPath: url.path) else { return try writeFile(text, to: url) }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        }

        failures += checkInTempDir("log activity uses the newest valid event, not scan time, file order or future timestamps") { dir in
            let log = logFile(in: dir)
            let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
            for t in [-5, -180, -70, 60] {
                try append(line(now.addingTimeInterval(Double(t)), output: 100), to: log)
            }
            let signal = ClaudeActivity.recentSignal(now: now, configDir: dir, hostHome: host, cache: .init())
            try assertEqual(signal.tokens, 200)
            try assertEqual(signal.lastCall, now.addingTimeInterval(-5))
            let signedIn = ClaudeActivity.recentSignal(now: now, configDir: dir, hostHome: host, cache: .init(),
                                                      since: now.addingTimeInterval(-10))
            try assertEqual(signedIn.tokens, 100)
            try assertEqual(signedIn.lastCall, now.addingTimeInterval(-5))
        }
        failures += checkInTempDir("unchanged log is not read again; appended bytes only") { dir in
            let log = logFile(in: dir)
            let now = Date()
            let first = line(now.addingTimeInterval(-30), output: 1000)
            try append(first, to: log)
            let cache = ClaudeActivity.LogCache()

            try assertEqual(tokens(dir, now: now, cache: cache), 1000)
            try assertEqual(cache.bytesRead, first.utf8.count)

            // Nothing changed: same answer, no bytes read.
            try assertEqual(tokens(dir, now: now, cache: cache), 1000)
            try assertEqual(cache.bytesRead, first.utf8.count)

            let second = line(now.addingTimeInterval(-10), output: 500)
            try append(second, to: log)
            try assertEqual(tokens(dir, now: now, cache: cache), 1500)
            try assertEqual(cache.bytesRead, first.utf8.count + second.utf8.count)
        }

        failures += checkInTempDir("half-written line waits for its newline and counts once") { dir in
            let log = logFile(in: dir)
            let now = Date()
            try append(line(now.addingTimeInterval(-30), output: 1000), to: log)
            let cache = ClaudeActivity.LogCache()
            _ = tokens(dir, now: now, cache: cache)

            let next = line(now.addingTimeInterval(-5), output: 200)
            let cut = next.index(next.startIndex, offsetBy: 40)
            try append(String(next[..<cut]), to: log)
            try assertEqual(tokens(dir, now: now, cache: cache), 1000)
            try append(String(next[cut...]), to: log)
            try assertEqual(tokens(dir, now: now, cache: cache), 1200)
            try assertEqual(tokens(dir, now: now, cache: cache), 1200)
        }

        failures += checkInTempDir("replaced or truncated log starts over") { dir in
            let log = logFile(in: dir)
            let now = Date()
            try append(line(now.addingTimeInterval(-30), output: 1000) + line(now.addingTimeInterval(-20), output: 1000), to: log)
            let cache = ClaudeActivity.LogCache()
            try assertEqual(tokens(dir, now: now, cache: cache), 2000)

            // Atomic replace: new inode, shorter file.
            try Data(line(now.addingTimeInterval(-10), output: 300).utf8).write(to: log, options: .atomic)
            try assertEqual(tokens(dir, now: now, cache: cache), 300)
        }

        failures += checkInTempDir("cached events still age out of the window") { dir in
            let log = logFile(in: dir)
            let now = Date()
            try append(line(now.addingTimeInterval(-30), output: 1000), to: log)
            let cache = ClaudeActivity.LogCache()
            try assertEqual(tokens(dir, now: now, cache: cache), 1000)
            let later = now.addingTimeInterval(ClaudeActivity.defaultWindow)
            try assertEqual(tokens(dir, now: later, cache: cache), 0)
        }

        failures += checkInTempDir("lines without assistant usage are skipped") { dir in
            let log = logFile(in: dir)
            let now = Date()
            let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-30))
            try append(#"{"type":"user","timestamp":"\#(stamp)","message":{"content":"assistant usage"}}"# + "\n", to: log)
            try append("not json\n", to: log)
            try append(line(now.addingTimeInterval(-20), output: 700), to: log)
            try assertEqual(tokens(dir, now: now, cache: .init()), 700)
        }

        failures += checkInTempDir("quiet project trees reuse paths but keep reading new calls and age out old calls") { dir in
            let log = logFile(in: dir)
            let now = Date()
            try append(line(now.addingTimeInterval(-30), output: 130), to: log)
            let discovery = ClaudeLogDiscovery()
            let cache = ClaudeActivity.LogCache(discovery: discovery)
            func read(_ at: Date) -> Int { tokens(dir, now: at, cache: cache) }
            try assertEqual(read(now), 130)
            try assertEqual(read(now), 130)
            try assertEqual(discovery.scanCount, 1)
            try append(line(now.addingTimeInterval(-10), output: 90), to: log)
            try assertEqual(read(now), 220)
            try assertEqual(read(now.addingTimeInterval(200)), 0)
            let before = discovery.scanCount
            try assertEqual(read(now.addingTimeInterval(901)), 0)
            try assertEqual(discovery.scanCount, before + 1)
            cache.evict(unseenSince: now.addingTimeInterval(902))
            try assertEqual(read(now.addingTimeInterval(903)), 0)
            try assertEqual(discovery.scanCount, before + 2)
        }

        failures += checkInTempDir("new nested sessions and resumed archival logs invalidate a quiet tree") { dir in
            let log = logFile(in: dir)
            let now = Date()
            try append(line(now.addingTimeInterval(-7200), output: 1), to: log)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: log.path)
            let discovery = ClaudeLogDiscovery()
            let cache = ClaudeActivity.LogCache(discovery: discovery)
            func read() -> Int { tokens(dir, now: now, cache: cache) }
            try assertEqual(read(), 0)
            let nested = dir.appendingPathComponent("projects/new/subagents")
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            try append(line(now.addingTimeInterval(-3), output: 23), to: nested.appendingPathComponent("new.jsonl"))
            try append(line(now.addingTimeInterval(-5), output: 17), to: log)
            // Real FSEvents delivery is asynchronous. Production samples every minute.
            let deadline = Date().addingTimeInterval(5)
            while read() != 40 && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            try assertEqual(read(), 40)
            try assertEqual(discovery.scanCount, 1)
            try fm.removeItem(at: log)
            try assertEqual(read(), 23)
        }

        failures += checkInTempDir("ignore hidden trees and links even when a cached project becomes a link") { dir in
            let log = logFile(in: dir)
            let now = Date()
            let hidden = dir.appendingPathComponent("projects/.hidden")
            try fm.createDirectory(at: hidden, withIntermediateDirectories: true)
            try append(line(now.addingTimeInterval(-5), output: 9), to: hidden.appendingPathComponent("s.jsonl"))
            try append(line(now.addingTimeInterval(-5), output: 31), to: log)
            try fm.createSymbolicLink(at: dir.appendingPathComponent("projects/link.jsonl"), withDestinationURL: log)
            let cache = ClaudeActivity.LogCache(discovery: ClaudeLogDiscovery())
            try assertEqual(tokens(dir, now: now, cache: cache), 31)
            let project = log.deletingLastPathComponent()
            try fm.removeItem(at: project)
            try fm.createSymbolicLink(at: project, withDestinationURL: hidden)
            try assertEqual(tokens(dir, now: now, cache: cache), 0)
        }

        return failures
    }
}
