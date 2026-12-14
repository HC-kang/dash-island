import Foundation

enum ClaudeAdapterSuite {
    static func run() -> Int {
        print("ClaudeAdapterSuite")
        var failures = 0
        failures += check("host log fallback only for the account logged in on host") {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("di-activity-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tmp) }
            func home(_ name: String, uuid: String) throws -> URL {
                let dir = tmp.appendingPathComponent(name)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data(#"{"oauthAccount":{"accountUuid":"\#(uuid)","organizationUuid":"org"}}"#.utf8)
                    .write(to: dir.appendingPathComponent(".claude.json"))
                return dir
            }
            let now = Date()
            let host = try home("host", uuid: "a")
            let projects = host.appendingPathComponent(".claude/projects/p")
            try fm.createDirectory(at: projects, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-30))
            try Data(#"{"type":"assistant","timestamp":"\#(stamp)","message":{"usage":{"output_tokens":1000}}}"#.utf8)
                .write(to: projects.appendingPathComponent("s.jsonl"))
            let same = try home("same", uuid: "a")
            let other = try home("other", uuid: "b")
            try assertEqual(ClaudeActivity.recentWeightedTokens(now: now, configDir: same, hostHome: host), 1000)
            try assertEqual(ClaudeActivity.recentWeightedTokens(now: now, configDir: other, hostHome: host), 0)
        }
        failures += check("parse utilization percent → usedFraction") {
            let json = """
            {
              "five_hour": { "utilization": 42.5, "resets_at": "2026-07-19T12:00:00Z" },
              "seven_day": { "utilization": 10, "resets_at": 1721404800 }
            }
            """
            let data = Data(json.utf8)
            let snap = ClaudeAdapter.parseUsageResponse(data: data, plan: "pro", fetchedAt: Date(timeIntervalSince1970: 0))
            try assertEqual(snap.error, nil as UsageError?)
            try assertEqual(snap.plan, "pro")
            try assertEqual(snap.primary.usedFraction, 0.425, accuracy: 0.0001)
            try assertEqual(snap.secondary?.usedFraction ?? -1, 0.10, accuracy: 0.0001)
            // ISO8601 without fractional seconds
            try assertEqual(snap.primary.resetAt?.timeIntervalSince1970 ?? -1, 1_784_462_400, accuracy: 1)
            // unix seconds
            try assertEqual(snap.secondary?.resetAt?.timeIntervalSince1970 ?? -1, 1_721_404_800, accuracy: 0.001)
        }
        failures += check("utilization in (0,1] is percent not already-normalized") {
            // 0.5 means 0.5% used → 0.005 fraction (not 50%).
            let json = """
            { "five_hour": { "utilization": 0.5 }, "seven_day": { "utilization": 1 } }
            """
            let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: nil)
            try assertEqual(snap.primary.usedFraction, 0.005, accuracy: 0.00001)
            try assertEqual(snap.secondary?.usedFraction ?? -1, 0.01, accuracy: 0.00001)
        }
        failures += check("missing windows are not reported, never a real 0%") {
            let snap = ClaudeAdapter.parseUsageResponse(data: Data("{}".utf8), plan: nil)
            try assertEqual(snap.error, nil as UsageError?)
            try assertTrue(!snap.primary.isReported, "no windows → placeholder, not last-good")
            try assertEqual(snap.primary.kind, UsageWindowKind.fiveHour)
            try assertTrue(snap.secondary == nil)
            let nulls = ClaudeAdapter.parseUsageResponse(
                data: Data(#"{"five_hour":null,"seven_day":null}"#.utf8),
                plan: nil
            )
            try assertTrue(!nulls.primary.isReported)
            try assertTrue(nulls.secondary == nil)
        }
        failures += check("null seven_day is no weekly ring, not a 0% one") {
            let json = #"{"five_hour":{"utilization":12},"seven_day":null}"#
            let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: nil)
            try assertEqual(snap.primary.usedFraction, 0.12, accuracy: 0.0001)
            try assertTrue(snap.secondary == nil, "JSON null must not become a 0% week")
            let noNumber = #"{"five_hour":{"utilization":12},"seven_day":{"resets_at":null}}"#
            try assertTrue(ClaudeAdapter.parseUsageResponse(data: Data(noNumber.utf8), plan: nil).secondary == nil)
        }
        failures += check("null or absent Claude session promotes weekly and keeps Fable separate") {
            for session in ["", #""five_hour":null,"#] {
                let json = """
                {\(session)"seven_day":{"utilization":10,"resets_at":1800500000},
                 "limits":[{"kind":"weekly_scoped","percent":1,"scope":{"model":{"display_name":"Fable"}}}]}
                """
                let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: "Max")
                try assertTrue(snap.claudeWeeklyOnly == true && snap.secondary == nil)
                try assertEqual(snap.primary.kind, .weekly)
                try assertEqual(snap.primary.usedFraction, 0.10, accuracy: 0.0001)
                try assertEqual(snap.preferredBurnWindow, snap.primary)
                try assertEqual(snap.modelWindows.map(\.displayLabel), ["Fable"])
                try assertEqual(UsageOrchestrator.hoverWindows(snapshot: snap, mode: .used).map(\.label), ["wk", "Fable"])
                let data = try JSONEncoder().encode(snap)
                try assertEqual(try JSONDecoder().decode(UsageSnapshot.self, from: data), snap)
            }
        }
        failures += check("reported zero stays a session regardless of plan and after cache restore") {
            for session in [#""five_hour":{"utilization":0}"#, #""limits":[{"kind":"session","percent":0}]"#] {
                let json = "{\(session),\"seven_day\":{\"utilization\":30}}"
                let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: "Max")
                try assertTrue(snap.primary.isReported && snap.claudeWeeklyOnly != true)
                try assertEqual(snap.primary.kind, .fiveHour)
                try assertEqual(snap.primary.usedFraction, 0, accuracy: 0.0001)
                try assertEqual(snap.restoredForDisplay(vendor: "claude"), snap)
                var legacy = snap
                legacy.primary.reported = nil
                try assertEqual(legacy.restoredForDisplay(vendor: "claude").primary.kind, .weekly)
                try assertEqual(legacy.restoredForDisplay(vendor: "codex"), legacy)
            }
        }
        failures += check("malformed Claude session never authorizes a weekly-only plan") {
            let json = #"{"five_hour":{"resets_at":1800000001},"seven_day":{"utilization":30}}"#
            let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: "Max")
            try assertEqual(snap.primary.kind, .weekly)
            try assertTrue(snap.claudeWeeklyOnly != true)
        }
        failures += check("invalid JSON → parse error") {
            let snap = ClaudeAdapter.parseUsageResponse(data: Data("not-json".utf8), plan: nil)
            try assertEqual(snap.error, UsageError.parse("parse error"))
        }
        failures += check("huge or non-finite numbers never trap") {
            try assertTrue(ClaudeAdapter.jsonInt64(1e20) == nil)
            try assertTrue(ClaudeAdapter.jsonInt64(-1e20) == nil)
            try assertTrue(ClaudeAdapter.jsonInt64("inf") == nil)
            try assertTrue(ClaudeAdapter.jsonInt64("nan") == nil)
            try assertEqual(ClaudeAdapter.jsonInt64(42.6), 43)
            try assertEqual(ClaudeAdapter.jsonInt64("-5"), 0)
            try assertTrue(ClaudeAdapter.jsonNumber("inf") == nil)
            let json = #"{"five_hour":{"used_tokens":1e20,"limit_tokens":"inf","utilization":10}}"#
            let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: nil)
            try assertEqual(snap.primary.usedFraction, 0.10, accuracy: 0.0001)
            try assertTrue(snap.primary.usedTokens == nil)
        }
        failures += check("clamp utilization above 100") {
            let json = #"{ "five_hour": { "utilization": 150 } }"#
            let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: nil)
            try assertEqual(snap.primary.usedFraction, 1.0, accuracy: 0.0001)
        }
        failures += check("limits[] weekly_scoped Fable → tertiary ring") {
            let json = """
            {
              "five_hour": { "utilization": 10 },
              "seven_day": { "utilization": 20 },
              "limits": [
                {
                  "kind": "weekly_scoped",
                  "percent": 38,
                  "is_active": true,
                  "resets_at": "2026-07-19T20:00:00Z",
                  "scope": { "model": { "display_name": "Fable" } }
                },
                {
                  "kind": "weekly_scoped",
                  "percent": 12,
                  "is_active": true,
                  "scope": { "model": { "display_name": "Other" } }
                }
              ]
            }
            """
            let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: nil)
            try assertEqual(snap.primary.usedFraction, 0.10, accuracy: 0.0001)
            try assertEqual(snap.secondary?.usedFraction ?? -1, 0.20, accuracy: 0.0001)
            try assertEqual(snap.tertiary?.displayLabel, "Fable")
            try assertEqual(snap.tertiary?.usedFraction ?? -1, 0.38, accuracy: 0.0001)
            // Non-Fable scoped stays as hover extra.
            try assertEqual(Double(snap.extras.count), 1, accuracy: 0)
            try assertEqual(snap.extras[0].displayLabel, "Other")
            // Burn stays on 5h — tertiary excluded.
            try assertEqual(snap.preferredBurnWindow.kind, UsageWindowKind.fiveHour)
        }
        failures += check("inactive Fable still promoted (live Max shape)") {
            // Live accounts often send is_active:false with a real Fable percent.
            let json = """
            {
              "five_hour": { "utilization": 3 },
              "seven_day": { "utilization": 28 },
              "limits": [
                { "kind": "session", "percent": 3, "is_active": false },
                { "kind": "weekly_all", "percent": 28, "is_active": true },
                {
                  "kind": "weekly_scoped",
                  "percent": 1,
                  "is_active": false,
                  "resets_at": "2026-08-16T20:00:00Z",
                  "scope": { "model": { "display_name": "Fable" } }
                }
              ]
            }
            """
            let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: nil)
            try assertEqual(snap.tertiary?.displayLabel, "Fable")
            try assertEqual(snap.tertiary?.usedFraction ?? -1, 0.01, accuracy: 0.0001)
        }
        failures += check("parse credentials JSON") {
            let json = """
            {"claudeAiOauth":{"accessToken":"at-test","refreshToken":"rt","subscriptionType":"max"}}
            """
            let creds = ClaudeAdapter.parseCredentialsJSON(Data(json.utf8))
            try assertEqual(creds?.accessToken, "at-test")
            try assertEqual(creds?.subscriptionType, "max")
            try assertEqual(creds?.refreshToken, "rt")
        }
        failures += check("always probe; refresh only after usage 401") {
            let now = Date()
            let future = now.addingTimeInterval(30 * 60)
            let slightlyPast = now.addingTimeInterval(-10 * 60)
            let hoursPast = now.addingTimeInterval(-3 * 3600)
            let fresh = ClaudeAdapter.ClaudeCreds(
                accessToken: "a", refreshToken: "r", subscriptionType: nil, expiresAt: future, rawJSON: nil
            )
            let softExpired = ClaudeAdapter.ClaudeCreds(
                accessToken: "a", refreshToken: "r", subscriptionType: nil, expiresAt: slightlyPast, rawJSON: nil
            )
            let hoursDead = ClaudeAdapter.ClaudeCreds(
                accessToken: "a", refreshToken: "r", subscriptionType: nil, expiresAt: hoursPast, rawJSON: nil
            )
            let noRefresh = ClaudeAdapter.ClaudeCreds(
                accessToken: "a", refreshToken: nil, subscriptionType: nil, expiresAt: slightlyPast, rawJSON: nil
            )
            try assertTrue(!ClaudeAdapter.shouldAttemptRefresh(after: nil, credentials: fresh, now: now))
            try assertTrue(
                !ClaudeAdapter.shouldAttemptRefresh(
                    after: .rateLimited(retryAfter: nil),
                    credentials: softExpired,
                    now: now
                )
            )
            try assertTrue(ClaudeAdapter.shouldAttemptRefresh(after: .authRequired, credentials: softExpired, now: now))
            try assertTrue(ClaudeAdapter.shouldAttemptRefresh(after: .authRequired, credentials: hoursDead, now: now))
            try assertTrue(!ClaudeAdapter.shouldAttemptRefresh(after: .authRequired, credentials: noRefresh, now: now))
            try assertTrue(ClaudeAdapter.shouldRefresh(fresh) == false)
            try assertTrue(ClaudeAdapter.shouldRefresh(softExpired))
            try assertTrue(ClaudeAdapter.shouldRefresh(noRefresh) == false)
        }
        failures += check("managed-file adoption requires a rotated access token") {
            let current = ClaudeAdapter.ClaudeCreds(
                accessToken: "new-access",
                refreshToken: "new-refresh",
                subscriptionType: "max",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            try assertTrue(ClaudeAdapter.shouldAdopt(current, failedAccessToken: "old-access"))
            try assertTrue(!ClaudeAdapter.shouldAdopt(current, failedAccessToken: "new-access"))
            try assertTrue(!ClaudeAdapter.shouldAdopt(current, failedAccessToken: nil))
        }
        failures += check("reauth rejects leftover access even with future expiresAt") {
            // 8148deb: leftover same access after snapshot, even when expiresAt is +1h.
            let leftover = ClaudeAdapter.ClaudeCreds(
                accessToken: "old-access",
                refreshToken: "rt",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            try assertTrue(!ClaudeAdapter.isAcceptableLogin(leftover, priorAccessToken: "old-access"))
            try assertTrue(!ClaudeAdapter.isAcceptableLogin(
                leftover,
                priorAccessToken: "old-access",
                priorRefreshToken: "rt"
            ))
            // beginAdd (prior nil) still accepts any non-empty harvest.
            try assertTrue(ClaudeAdapter.isAcceptableLogin(leftover, priorAccessToken: nil))
            try assertTrue(!ClaudeAdapter.isAcceptableLogin(
                ClaudeAdapter.ClaudeCreds(
                    accessToken: "",
                    refreshToken: nil,
                    subscriptionType: nil,
                    expiresAt: nil,
                    rawJSON: nil
                ),
                priorAccessToken: nil
            ))
        }
        failures += check("reauth rejects leftover session that only rotated access (H1)") {
            // Same refresh_token + new access = leftover grant, not a new login.
            let rotatedLeftover = ClaudeAdapter.ClaudeCreds(
                accessToken: "new-access",
                refreshToken: "rt-same",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            try assertTrue(!ClaudeAdapter.isAcceptableLogin(
                rotatedLeftover,
                priorAccessToken: "old-access",
                priorRefreshToken: "rt-same"
            ))
            // New access *and* new refresh is a real session (browser reauth).
            let fresh = ClaudeAdapter.ClaudeCreds(
                accessToken: "new-access",
                refreshToken: "rt-new",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            try assertTrue(ClaudeAdapter.isAcceptableLogin(
                fresh,
                priorAccessToken: "old-access",
                priorRefreshToken: "rt-same"
            ))
        }
        failures += check("security -w stdout parses Claude credentials JSON") {
            let json = """
            {"claudeAiOauth":{"accessToken":"at-from-kc","refreshToken":"rt-from-kc","subscriptionType":"max","expiresAt":1}}
            """
            let creds = ClaudeAdapter.parseSecurityPasswordStdout(Data(json.utf8))
            try assertEqual(creds?.accessToken, "at-from-kc")
            try assertEqual(creds?.refreshToken, "rt-from-kc")
            try assertTrue(ClaudeAdapter.parseSecurityPasswordStdout(Data()) == nil)
        }
        failures += check("CLI ping is 6h gated per managed dir") {
            let dir = URL(fileURLWithPath: "/tmp/dash-island-claude-ping-\(UUID().uuidString)", isDirectory: true)
            let key = "DashIsland.ClaudeCLIPing.\(dir.path)"
            UserDefaults.standard.removeObject(forKey: key)
            defer { UserDefaults.standard.removeObject(forKey: key) }
            try assertTrue(!ClaudeAdapter.pingRecentlyAttempted(configDir: dir))
            ClaudeAdapter.markPingAttempted(configDir: dir)
            try assertTrue(ClaudeAdapter.pingRecentlyAttempted(configDir: dir))
        }
        failures += check("applyRefreshedToken merges access + rotated refresh") {
            let existing = Data("""
            {"claudeAiOauth":{"accessToken":"old","refreshToken":"rt-old","subscriptionType":"max","expiresAt":1}}
            """.utf8)
            let response = Data("""
            {"access_token":"new-at","expires_in":3600,"refresh_token":"rt-new"}
            """.utf8)
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            guard let updated = ClaudeAdapter.applyRefreshedToken(
                existingJSON: existing,
                responseJSON: response,
                now: now
            ) else {
                try assertTrue(false, "expected merge")
                return
            }
            let creds = ClaudeAdapter.parseCredentialsJSON(updated)
            try assertEqual(creds?.accessToken, "new-at")
            try assertEqual(creds?.refreshToken, "rt-new")
            try assertEqual(creds?.subscriptionType, "max")
            let exp = creds?.expiresAt?.timeIntervalSince1970 ?? -1
            try assertEqual(exp, 1_700_000_000 + 3600, accuracy: 1)
        }
        failures += check("expiresAt milliseconds epoch") {
            // Claude Code stores expiresAt in ms — we only parse and store it.
            let ms = 1_784_481_820_799
            let json = """
            {"claudeAiOauth":{"accessToken":"at","expiresAt":\(ms)}}
            """
            let creds = ClaudeAdapter.parseCredentialsJSON(Data(json.utf8))
            let expected = Double(ms) / 1000
            try assertEqual(
                creds?.expiresAt?.timeIntervalSince1970 ?? -1,
                expected,
                accuracy: 0.001
            )
        }
        failures += check("utilization accepts integer JSON numbers") {
            let json = #"{ "five_hour": { "utilization": 20 }, "seven_day": { "utilization": 3 } }"#
            let snap = ClaudeAdapter.parseUsageResponse(data: Data(json.utf8), plan: nil)
            try assertEqual(snap.primary.usedFraction, 0.20, accuracy: 0.0001)
            try assertEqual(snap.secondary?.usedFraction ?? -1, 0.03, accuracy: 0.0001)
        }
        failures += check("empty access token rejected") {
            let json = #"{"claudeAiOauth":{"accessToken":""}}"#
            try assertTrue(ClaudeAdapter.parseCredentialsJSON(Data(json.utf8)) == nil)
        }
        failures += check("credentials are file-only (no keychain helper)") {
            let dir = URL(fileURLWithPath: "/tmp/dash-island-test-config-missing", isDirectory: true)
            try assertTrue(ClaudeAdapter.readCredentials(configDir: dir) == nil)
            try assertTrue(ClaudeAdapter.readCredentialsFile(configDir: dir) == nil)
        }
        failures += check("scoped keychain service is stable 8-hex suffix") {
            let dir = URL(fileURLWithPath: "/tmp/dash-island-test-config", isDirectory: true)
            let service = ClaudeAdapter.scopedKeychainService(for: dir)
            try assertTrue(service.hasPrefix("Claude Code-credentials-"))
            let suffix = String(service.dropFirst("Claude Code-credentials-".count))
            try assertEqual(suffix.count, 8)
            try assertEqual(ClaudeAdapter.scopedKeychainService(for: dir), service)
        }
        failures += check("resets_at fractional ISO8601") {
            let date = ClaudeAdapter.parseResetsAt("2026-07-19T12:00:00.500Z")
            try assertTrue(date != nil)
        }
        failures += check("registry includes claude") {
            try assertTrue(VendorRegistry.adapter(for: "claude") != nil)
            try assertEqual(VendorRegistry.adapter(for: "claude")?.displayName, "Claude")
            // Usage GET floor only. Refresh spacing has its own gates, so tying the
            // GET to them (the old 1_800) just left rings ~30m stale.
            try assertEqual(VendorRegistry.adapter(for: "claude")?.minPollSeconds, 60)
        }
        failures += check("hours-dead access still may refresh when refresh_token present") {
            // Was a hard 45m cut — left accounts permanently quiet after 429 windows.
            let expMs = Int((Date().timeIntervalSince1970 - 3 * 3600) * 1000) // 3h dead
            let json = """
            {"claudeAiOauth":{"accessToken":"sk-ant-oat01-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","refreshToken":"sk-ant-ort01-refresh-token-value-here-xxxx","expiresAt":\(expMs)}}
            """
            let creds = ClaudeAdapter.parseCredentialsJSON(Data(json.utf8))!
            try assertTrue(ClaudeAdapter.canAttemptRefresh(creds))
            try assertTrue(ClaudeAdapter.shouldRefresh(creds))
        }
        failures += check("slightly stale token may refresh") {
            let expMs = Int((Date().timeIntervalSince1970 - 10 * 60) * 1000) // 10m past
            let json = """
            {"claudeAiOauth":{"accessToken":"sk-ant-oat01-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","refreshToken":"sk-ant-ort01-refresh-token-value-here-yyyy","expiresAt":\(expMs)}}
            """
            let creds = ClaudeAdapter.parseCredentialsJSON(Data(json.utf8))!
            try assertTrue(ClaudeAdapter.canAttemptRefresh(creds))
            try assertTrue(ClaudeAdapter.shouldRefresh(creds))
        }
        failures += check("week-old access without refresh expiry cannot refresh") {
            let expMs = Int((Date().timeIntervalSince1970 - 10 * 24 * 3600) * 1000)
            let json = """
            {"claudeAiOauth":{"accessToken":"sk-ant-oat01-cccccccccccccccccccccccccccccccccccccccc","refreshToken":"sk-ant-ort01-refresh-token-value-here-zzzz","expiresAt":\(expMs)}}
            """
            let creds = ClaudeAdapter.parseCredentialsJSON(Data(json.utf8))!
            try assertTrue(!ClaudeAdapter.canAttemptRefresh(creds))
        }
        failures += check("soft error must not become last-good retainable") {
            let errSnap = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0, kind: .fiveHour),
                secondary: nil,
                plan: nil,
                fetchedAt: Date(),
                error: .rateLimited(retryAfter: nil)
            )
            try assertTrue(!UsageSnapshotMerge.shouldRetainPreviousRings(previous: errSnap))
            let good = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0.42, kind: .fiveHour),
                secondary: nil,
                plan: "pro",
                fetchedAt: Date()
            )
            try assertTrue(UsageSnapshotMerge.shouldRetainPreviousRings(previous: good))
        }
        failures += check("setup-token is long-lived and skips refresh") {
            let tok = "sk-ant-oat01-" + String(repeating: "x", count: 80)
            let json = "{\"claudeAiOauth\":{\"accessToken\":\"\(tok)\",\"dashIslandLongLived\":true}}"
            let creds = ClaudeAdapter.parseCredentialsJSON(Data(json.utf8))
            try assertTrue(creds != nil)
            try assertTrue(ClaudeAdapter.isLongLived(creds!))
            try assertTrue(!ClaudeAdapter.shouldRefresh(creds!))
            try assertTrue(!ClaudeAdapter.isExpired(creds!))
        }
        failures += check("CLI oauth with refresh still needs refresh near expiry") {
            let expMs = Int((Date().timeIntervalSince1970 - 60) * 1000)
            let json = """
            {"claudeAiOauth":{"accessToken":"sk-ant-oat01-short","refreshToken":"sk-ant-ort01-refresh-token-value-here","expiresAt":\(expMs)}}
            """
            let creds = ClaudeAdapter.parseCredentialsJSON(Data(json.utf8))
            try assertTrue(creds != nil)
            // Has refresh → not treated as setup-token long-lived solely by oat prefix if refresh present
            // actually access is oat but has refresh - isLongLived checks longLived flag first, then !hasRefresh && looksLike
            // has refresh so isLongLived false unless flagged
            try assertTrue(!ClaudeAdapter.isLongLived(creds!))
            try assertTrue(ClaudeAdapter.shouldRefresh(creds!))
        }
        failures += check("multi-account isolation is path-based (separate config dirs)") {
            let a = URL(fileURLWithPath: "/tmp/dash-claude-acct-a", isDirectory: true)
            let b = URL(fileURLWithPath: "/tmp/dash-claude-acct-b", isDirectory: true)
            try assertTrue(a.path != b.path)
            let fileA = a.appendingPathComponent(".credentials.json")
            let fileB = b.appendingPathComponent(".credentials.json")
            try assertTrue(fileA.path != fileB.path)
            try assertTrue(ClaudeAdapter.readCredentials(configDir: a) == nil)
            try assertTrue(ClaudeAdapter.readCredentials(configDir: b) == nil)
        }
        failures += check("scoped keychain service never targets the unsuffixed default item") {
            let a = try makeTempDir()
            let b = try makeTempDir()
            defer {
                try? FileManager.default.removeItem(at: a)
                try? FileManager.default.removeItem(at: b)
            }
            let svcA = ClaudeAdapter.scopedKeychainService(for: a)
            let svcB = ClaudeAdapter.scopedKeychainService(for: b)
            try assertTrue(svcA != svcB, "distinct dirs must hash to distinct services")
            try assertTrue(svcA.hasPrefix("Claude Code-credentials-"))
            try assertTrue(svcB.hasPrefix("Claude Code-credentials-"))
            try assertEqual(String(svcA.dropFirst("Claude Code-credentials-".count)).count, 8)
            try assertTrue(svcA != "Claude Code-credentials")
            try assertTrue(svcB != "Claude Code-credentials")
            try assertTrue(!svcA.hasSuffix("-"))
        }
        failures += check("existingCredentials / capture prefer the managed file") {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            try assertTrue(ClaudeAdapter.existingCredentials(configDir: dir) == nil)
            try assertTrue(ClaudeAdapter.captureLoginCredentials(configDir: dir) == nil)
            try assertTrue(ClaudeAdapter.readCredentials(configDir: dir) == nil)

            let written = ClaudeAdapter.ClaudeCreds(
                accessToken: "file-access-A",
                refreshToken: "file-refresh-A",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            ClaudeAdapter.persistCredentialsFile(creds: written, configDir: dir, overwrite: true)
            try assertEqual(ClaudeAdapter.existingCredentials(configDir: dir)?.accessToken, "file-access-A")
            try assertEqual(ClaudeAdapter.captureLoginCredentials(configDir: dir)?.accessToken, "file-access-A")
            try assertEqual(ClaudeAdapter.readCredentials(configDir: dir)?.refreshToken, "file-refresh-A")
        }
        failures += check("clearManagedCredentials deletes the file and last-good (H6)") {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let creds = ClaudeAdapter.ClaudeCreds(
                accessToken: "wipe-me",
                refreshToken: "rt",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            ClaudeAdapter.persistCredentialsFile(creds: creds, configDir: dir, overwrite: true)
            let good = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0.42, kind: .fiveHour),
                secondary: nil,
                plan: "pro",
                fetchedAt: Date()
            )
            let lastGoodURL = CredentialStore.lastGoodUsageURL(inDirectory: dir)
            // Placeholder (vendor reported no windows) must never be written as last-good.
            var placeholder = good
            placeholder.primary.reported = false
            try assertTrue(!UsageOrchestrator.saveLastGood(placeholder, to: lastGoodURL))
            try assertTrue(!FileManager.default.fileExists(atPath: lastGoodURL.path))
            try assertTrue(UsageOrchestrator.saveLastGood(good, to: lastGoodURL))
            try assertTrue(FileManager.default.fileExists(atPath: lastGoodURL.path))

            ClaudeAdapter.clearManagedCredentials(configDir: dir)

            try assertTrue(ClaudeAdapter.readCredentialsFile(configDir: dir) == nil)
            try assertTrue(ClaudeAdapter.existingCredentials(configDir: dir) == nil)
            try assertTrue(!FileManager.default.fileExists(atPath: lastGoodURL.path))
            // Wipe must not invent a global Keychain service name.
            try assertTrue(ClaudeAdapter.scopedKeychainService(for: dir) != "Claude Code-credentials")
        }
        failures += check("credential file is 0600 and a failed write is reported") {
            let dir = try makeTempDir()
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
                try? FileManager.default.removeItem(at: dir)
            }
            let creds = ClaudeAdapter.ClaudeCreds(
                accessToken: "at", refreshToken: "rt", subscriptionType: nil, expiresAt: nil, rawJSON: nil
            )
            try assertTrue(ClaudeAdapter.persistCredentialsFile(creds: creds, configDir: dir, overwrite: true))
            let file = dir.appendingPathComponent(".credentials.json")
            let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
            try assertEqual(mode, 0o600)
            try FileManager.default.removeItem(at: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
            // commitHarvestedCredentials deletes the Keychain copy only after this is true.
            try assertTrue(!ClaudeAdapter.persistCredentialsFile(creds: creds, configDir: dir, overwrite: true))
        }
        failures += check("reauth composition: snapshot → wipe → leftover vs new session") {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let prior = ClaudeAdapter.ClaudeCreds(
                accessToken: "access-A",
                refreshToken: "refresh-A",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            ClaudeAdapter.persistCredentialsFile(creds: prior, configDir: dir, overwrite: true)
            let snap = ClaudeAdapter.existingCredentials(configDir: dir)
            try assertEqual(snap?.accessToken, "access-A")
            try assertEqual(snap?.refreshToken, "refresh-A")

            ClaudeAdapter.clearManagedCredentials(configDir: dir)
            try assertTrue(ClaudeAdapter.readCredentials(configDir: dir) == nil)

            let leftoverSameAccess = ClaudeAdapter.ClaudeCreds(
                accessToken: "access-A",
                refreshToken: "refresh-A",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(7200),
                rawJSON: nil
            )
            try assertTrue(!ClaudeAdapter.isAcceptableLogin(
                leftoverSameAccess,
                priorAccessToken: snap?.accessToken,
                priorRefreshToken: snap?.refreshToken
            ))

            let leftoverRotatedAccess = ClaudeAdapter.ClaudeCreds(
                accessToken: "access-B",
                refreshToken: "refresh-A",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(7200),
                rawJSON: nil
            )
            try assertTrue(!ClaudeAdapter.isAcceptableLogin(
                leftoverRotatedAccess,
                priorAccessToken: snap?.accessToken,
                priorRefreshToken: snap?.refreshToken
            ))

            let fresh = ClaudeAdapter.ClaudeCreds(
                accessToken: "access-B",
                refreshToken: "refresh-B",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(7200),
                rawJSON: nil
            )
            try assertTrue(ClaudeAdapter.isAcceptableLogin(
                fresh,
                priorAccessToken: snap?.accessToken,
                priorRefreshToken: snap?.refreshToken
            ))
            ClaudeAdapter.persistCredentialsFile(creds: fresh, configDir: dir, overwrite: true)
            try assertEqual(ClaudeAdapter.readCredentials(configDir: dir)?.accessToken, "access-B")
        }
        failures += check("shouldAttemptRefresh: 401 only; never 429/nil; long-lived and 7d stale") {
            let now = Date()
            let live = ClaudeAdapter.ClaudeCreds(
                accessToken: "a",
                refreshToken: "r",
                subscriptionType: nil,
                expiresAt: now.addingTimeInterval(3600),
                rawJSON: nil
            )
            let longLived = ClaudeAdapter.ClaudeCreds(
                accessToken: "sk-ant-oat01-" + String(repeating: "x", count: 80),
                refreshToken: nil,
                subscriptionType: nil,
                expiresAt: nil,
                longLived: true,
                rawJSON: nil
            )
            let weekStale = ClaudeAdapter.ClaudeCreds(
                accessToken: "a",
                refreshToken: "r",
                subscriptionType: nil,
                expiresAt: now.addingTimeInterval(-8 * 24 * 3600),
                rawJSON: nil
            )
            try assertTrue(!ClaudeAdapter.shouldAttemptRefresh(after: nil, credentials: live, now: now))
            try assertTrue(!ClaudeAdapter.shouldAttemptRefresh(
                after: .rateLimited(retryAfter: nil),
                credentials: live,
                now: now
            ))
            try assertTrue(ClaudeAdapter.shouldAttemptRefresh(after: .authRequired, credentials: live, now: now))
            // Probe maps 403 → authRequired; that is the 403-as-refresh path.
            try assertTrue(!ClaudeAdapter.shouldAttemptRefresh(after: .authRequired, credentials: longLived, now: now))
            try assertTrue(!ClaudeAdapter.shouldAttemptRefresh(after: .authRequired, credentials: weekStale, now: now))
            try assertTrue(!ClaudeAdapter.canAttemptRefresh(weekStale, now: now))
        }
        failures += check("shouldAdopt only when failed access is set and differs") {
            let creds = ClaudeAdapter.ClaudeCreds(
                accessToken: "live",
                refreshToken: "r",
                subscriptionType: nil,
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            try assertTrue(ClaudeAdapter.shouldAdopt(creds, failedAccessToken: "dead"))
            try assertTrue(!ClaudeAdapter.shouldAdopt(creds, failedAccessToken: "live"))
            try assertTrue(!ClaudeAdapter.shouldAdopt(creds, failedAccessToken: nil))
            try assertTrue(!ClaudeAdapter.shouldAdopt(creds, failedAccessToken: ""))
            // H8: adopted + 401 does not POST — refreshThenProbe only re-probes on .adopted.
            // Locked here as the helper contract (no live token host).
        }
        failures += check("usage smoke decision: 401 reject; 429/network soft keep; 200 pass (H2)") {
            let ok = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0.1, kind: .fiveHour),
                secondary: nil,
                plan: "pro",
                fetchedAt: Date()
            )
            try assertEqual(ClaudeAdapter.usageSmokeDecision(ok), ClaudeAdapter.UsageSmokeDecision.pass)
            try assertEqual(
                ClaudeAdapter.usageSmokeDecision(
                    UsageSnapshot(
                        primary: WindowUsage(usedFraction: 0, kind: .unknown),
                        secondary: nil,
                        plan: nil,
                        fetchedAt: Date(),
                        error: .authRequired
                    )
                ),
                ClaudeAdapter.UsageSmokeDecision.reject
            )
            try assertEqual(
                ClaudeAdapter.usageSmokeDecision(
                    UsageSnapshot(
                        primary: WindowUsage(usedFraction: 0, kind: .unknown),
                        secondary: nil,
                        plan: nil,
                        fetchedAt: Date(),
                        error: .rateLimited(retryAfter: nil)
                    )
                ),
                ClaudeAdapter.UsageSmokeDecision.softKeep
            )
            try assertEqual(
                ClaudeAdapter.usageSmokeDecision(
                    UsageSnapshot(
                        primary: WindowUsage(usedFraction: 0, kind: .unknown),
                        secondary: nil,
                        plan: nil,
                        fetchedAt: Date(),
                        error: .network("timeout")
                    )
                ),
                ClaudeAdapter.UsageSmokeDecision.softKeep
            )
        }
        failures += check("stored setup-token file stays long-lived in a temp dir") {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let tok = "sk-ant-oat01-" + String(repeating: "z", count: 80)
            let pasted = ClaudeAdapter.ClaudeCreds(
                accessToken: tok, refreshToken: nil, subscriptionType: nil, expiresAt: nil,
                longLived: true, rawJSON: nil
            )
            try assertTrue(ClaudeAdapter.persistCredentialsFile(creds: pasted, configDir: dir, overwrite: true))
            let installed = ClaudeAdapter.readCredentials(configDir: dir)
            try assertTrue(installed != nil)
            try assertTrue(ClaudeAdapter.isLongLived(installed!))
            try assertTrue(!ClaudeAdapter.shouldAttemptRefresh(
                after: .authRequired,
                credentials: installed!
            ))
            let oatWithRefresh = ClaudeAdapter.ClaudeCreds(
                accessToken: tok,
                refreshToken: "sk-ant-ort01-refresh-token-value-here",
                subscriptionType: nil,
                expiresAt: Date().addingTimeInterval(-60),
                rawJSON: nil
            )
            try assertTrue(ClaudeAdapter.looksLikeSetupToken(tok))
            try assertTrue(!ClaudeAdapter.isLongLived(oatWithRefresh))
        }
        failures += check("requireCredentials is file-only (H10)") {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            do {
                _ = try ClaudeAdapter.requireCredentials(configDir: dir)
                try assertTrue(false, "empty dir must not harvest a leftover session")
            } catch let error as ClaudeAdapterError {
                try assertEqual(error, ClaudeAdapterError.credentialsMissing(configDir: dir.path))
            }
            ClaudeAdapter.persistCredentialsFile(
                creds: ClaudeAdapter.ClaudeCreds(
                    accessToken: "file-only",
                    refreshToken: "rt",
                    subscriptionType: "pro",
                    expiresAt: Date().addingTimeInterval(3600),
                    rawJSON: nil
                ),
                configDir: dir,
                overwrite: true
            )
            try assertEqual(try ClaudeAdapter.requireCredentials(configDir: dir).accessToken, "file-only")
        }
        failures += check("failed reauth rollback wipes a smoke-rejected harvest") {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            ClaudeAdapter.persistCredentialsFile(
                creds: ClaudeAdapter.ClaudeCreds(
                    accessToken: "rejected-harvest",
                    refreshToken: "rt-new",
                    subscriptionType: "pro",
                    expiresAt: Date().addingTimeInterval(3600),
                    rawJSON: nil
                ),
                configDir: dir,
                overwrite: true
            )
            let lastGood = CredentialStore.lastGoodUsageURL(inDirectory: dir)
            let snap = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0.2, kind: .fiveHour),
                secondary: nil,
                plan: "pro",
                fetchedAt: Date()
            )
            try assertTrue(UsageOrchestrator.saveLastGood(snap, to: lastGood))
            // Same helper reauthenticate/beginAdd catch now call after smoke reject.
            ClaudeAdapter.clearManagedCredentials(configDir: dir)
            try assertTrue(ClaudeAdapter.readCredentials(configDir: dir) == nil)
            try assertTrue(!FileManager.default.fileExists(atPath: lastGood.path))
        }
        failures += check("last-good encode/decode refuses error snapshots") {
            let errSnap = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0, kind: .fiveHour),
                secondary: nil,
                plan: nil,
                fetchedAt: Date(),
                error: .authRequired
            )
            try assertTrue(UsageOrchestrator.encodeLastGood(errSnap) == nil)
            let good = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0.5, kind: .fiveHour),
                secondary: nil,
                plan: "max",
                fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            guard let data = UsageOrchestrator.encodeLastGood(good) else {
                try assertTrue(false, "expected encode")
                return
            }
            try assertEqual(UsageOrchestrator.decodeLastGood(data)?.plan, "max")
            // Decode must drop a payload that carries an error.
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .millisecondsSince1970
            let dirty = try encoder.encode(errSnap)
            try assertTrue(UsageOrchestrator.decodeLastGood(dirty) == nil)
        }
        failures += check("parse refreshTokenExpiresAt milliseconds") {
            let accessMs = Int((Date().timeIntervalSince1970 + 8 * 3600) * 1000)
            let refreshMs = Int((Date().timeIntervalSince1970 + 27 * 24 * 3600) * 1000)
            let json = """
            {"claudeAiOauth":{"accessToken":"at","refreshToken":"rt","expiresAt":\(accessMs),"refreshTokenExpiresAt":\(refreshMs)}}
            """
            let creds = ClaudeAdapter.parseCredentialsJSON(Data(json.utf8))
            try assertEqual(creds?.refreshToken, "rt")
            let left = creds?.refreshExpiresAt?.timeIntervalSinceNow ?? -1
            try assertTrue(left > 26 * 24 * 3600, "refresh expiry should be ~27d, got \(left)s")
        }
        failures += check("week-old access still refreshable when refreshTokenExpiresAt is live") {
            let now = Date()
            let creds = ClaudeAdapter.ClaudeCreds(
                accessToken: "a",
                refreshToken: "r",
                subscriptionType: nil,
                expiresAt: now.addingTimeInterval(-10 * 24 * 3600),
                refreshExpiresAt: now.addingTimeInterval(20 * 24 * 3600),
                rawJSON: nil
            )
            try assertTrue(ClaudeAdapter.canAttemptRefresh(creds, now: now))
        }
        failures += check("proactive refresh: 5m access skew + 24h refresh-rotate") {
            let now = Date()
            let live = ClaudeAdapter.ClaudeCreds(
                accessToken: "a", refreshToken: "r", subscriptionType: nil,
                expiresAt: now.addingTimeInterval(30 * 60), rawJSON: nil
            )
            let fourMin = ClaudeAdapter.ClaudeCreds(
                accessToken: "a", refreshToken: "r", subscriptionType: nil,
                expiresAt: now.addingTimeInterval(4 * 60), rawJSON: nil
            )
            let refreshDying = ClaudeAdapter.ClaudeCreds(
                accessToken: "a", refreshToken: "r", subscriptionType: nil,
                expiresAt: now.addingTimeInterval(8 * 3600),
                refreshExpiresAt: now.addingTimeInterval(12 * 3600),
                rawJSON: nil
            )
            try assertTrue(!ClaudeAdapter.shouldProactiveRefresh(live, now: now))
            try assertTrue(ClaudeAdapter.shouldProactiveRefresh(fourMin, now: now))
            try assertTrue(ClaudeAdapter.shouldProactiveRefresh(refreshDying, now: now))
            try assertTrue(!ClaudeAdapter.shouldAttemptRefresh(after: nil, credentials: fourMin, now: now))
        }
        failures += check("harvestLogin ignores leftover file matching prior tokens") {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let prior = ClaudeAdapter.ClaudeCreds(
                accessToken: "access-A",
                refreshToken: "refresh-A",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            ClaudeAdapter.persistCredentialsFile(creds: prior, configDir: dir, overwrite: true)
            try assertTrue(
                ClaudeAdapter.harvestLoginCredentials(
                    configDir: dir,
                    priorAccessToken: "access-A",
                    priorRefreshToken: "refresh-A"
                ) == nil
            )
            let fresh = ClaudeAdapter.ClaudeCreds(
                accessToken: "access-B",
                refreshToken: "refresh-B",
                subscriptionType: "pro",
                expiresAt: Date().addingTimeInterval(3600),
                rawJSON: nil
            )
            ClaudeAdapter.commitHarvestedCredentials(creds: fresh, configDir: dir)
            try assertEqual(
                ClaudeAdapter.harvestLoginCredentials(
                    configDir: dir,
                    priorAccessToken: "access-A",
                    priorRefreshToken: "refresh-A"
                )?.accessToken,
                "access-B"
            )
            try assertEqual(ClaudeAdapter.readCredentials(configDir: dir)?.accessToken, "access-B")
        }
        failures += check("fatal oauth refresh errors are invalid_grant, not a random 400") {
            try assertTrue(
                ClaudeAdapter.isFatalOAuthRefreshError(
                    status: 400,
                    body: #"{"error":"invalid_grant","error_description":"expired"}"#
                )
            )
            try assertTrue(
                !ClaudeAdapter.isFatalOAuthRefreshError(status: 400, body: "<html>not found</html>")
            )
            try assertTrue(!ClaudeAdapter.isFatalOAuthRefreshError(status: 429, body: "invalid_grant"))
        }
        failures += check("token-host Retry-After is capped at 15m") {
            let now = Date()
            let fourHours = now.addingTimeInterval(4 * 3600)
            let capped = ClaudeAdapter.cappedTokenRetryDate(fourHours, now: now)
            try assertEqual(capped.timeIntervalSince(now), 15 * 60, accuracy: 1)
            let nilCap = ClaudeAdapter.cappedTokenRetryDate(nil, now: now)
            try assertEqual(nilCap.timeIntervalSince(now), 15 * 60, accuracy: 1)
            let fiveMin = now.addingTimeInterval(5 * 60)
            try assertEqual(
                ClaudeAdapter.cappedTokenRetryDate(fiveMin, now: now).timeIntervalSince(now),
                5 * 60,
                accuracy: 1
            )
        }
        failures += check("reauth 429/unavailable keeps the session; rejected goes to browser") {
            let live = ClaudeAdapter.ClaudeCreds(
                accessToken: "a", refreshToken: "r", subscriptionType: nil,
                expiresAt: Date().addingTimeInterval(3600), rawJSON: nil
            )
            try assertEqual(
                ClaudeAdapter.reauthStep(for: .success(live)),
                ClaudeAdapter.ReauthStep.finished
            )
            try assertEqual(
                ClaudeAdapter.reauthStep(for: .adopted(live)),
                ClaudeAdapter.ReauthStep.finished
            )
            try assertEqual(
                ClaudeAdapter.reauthStep(for: .rateLimited(nil)),
                ClaudeAdapter.ReauthStep.keepExisting
            )
            try assertEqual(
                ClaudeAdapter.reauthStep(for: .unavailable("token quiet")),
                ClaudeAdapter.ReauthStep.keepExisting
            )
            try assertEqual(
                ClaudeAdapter.reauthStep(for: .rejected),
                ClaudeAdapter.ReauthStep.needBrowser
            )
            try assertEqual(
                ClaudeAdapter.reauthStep(for: .skipped),
                ClaudeAdapter.ReauthStep.needBrowser
            )
            try assertEqual(
                ClaudeAdapter.reauthStep(for: .deferred(Date())),
                ClaudeAdapter.ReauthStep.keepExisting
            )
        }
        return failures
    }

    /// Refresh spacing is per account; only a token-host 429 quiets everyone.
    static func runGate() async -> Int {
        var failures = 0
        let suite = "DashIsland.tests.refreshGate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = ClaudeRefreshGate(defaults: defaults)
        let now = Date()
        let a = await gate.reserveAttempt(key: "a", gap: 900, now: now)
        let b = await gate.reserveAttempt(key: "b", gap: 900, now: now)
        let aAgain = await gate.reserveAttempt(key: "a", gap: 900, now: now.addingTimeInterval(60))
        failures += check("refresh gate spaces each account without starving the others") {
            try assertTrue(a == nil && b == nil, "first attempt per account reserves immediately")
            // Gate dates round-trip through UserDefaults as doubles — compare with
            // tolerance, not identity, or this check flakes about once in three runs.
            try assertEqual(
                aAgain?.timeIntervalSince1970 ?? 0,
                now.addingTimeInterval(900).timeIntervalSince1970,
                accuracy: 0.001
            )
        }
        await gate.noteRateLimited(until: now.addingTimeInterval(600), now: now)
        let c = await gate.reserveAttempt(key: "c", gap: 900, now: now)
        let reloaded = ClaudeRefreshGate(defaults: defaults)
        let bLater = await reloaded.reserveAttempt(key: "b", gap: 900, now: now.addingTimeInterval(700))
        let bOpen = await reloaded.reserveAttempt(key: "b", gap: 900, now: now.addingTimeInterval(901))
        failures += check("token host 429 quiets every account; gate state survives relaunch") {
            try assertEqual(
                c?.timeIntervalSince1970 ?? 0,
                now.addingTimeInterval(600).timeIntervalSince1970,
                accuracy: 0.001
            )
            try assertEqual(
                bLater?.timeIntervalSince1970 ?? 0,
                now.addingTimeInterval(900).timeIntervalSince1970,
                accuracy: 0.001
            )
            try assertTrue(bOpen == nil, "account may refresh once its own gap elapsed")
        }
        failures += check("pending refresh is soft with no red caption; only a dead refresh path demands reconnect") {
            try assertEqual(UsageSnapshotMerge.failureKind(.unavailable("refresh pending")), .soft)
            try assertTrue(UsageOrchestrator.caption(for: .unavailable("refresh pending"), vendorID: "claude") == nil)
            try assertEqual(UsageOrchestrator.caption(for: .authRequired, vendorID: "claude"), "needs sign-in")
        }
        return failures
    }

    private static func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-island-claude-auth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
