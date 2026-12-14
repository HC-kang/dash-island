import Foundation

enum CodexAdapterSuite {
    static func run() -> Int {
        print("CodexAdapterSuite")
        var failures = 0
        failures += check("Codex denial overrides spare quota and malformed access cannot authorize") {
            for flags in [#""allowed":false"#, #""allowed":true,"limit_reached":true"#, #""allowed":"true""#] {
                let json = """
                {"rate_limit":{\(flags),"primary_window":{"used_percent":20,"limit_window_seconds":18000},
                  "secondary_window":{"used_percent":10,"limit_window_seconds":604800}}}
                """
                let snap = CodexAdapter.parseUsageResponse(data: Data(json.utf8))
                try assertEqual(snap.ordinaryUsageAllowed, false)
            }
        }
        failures += check("Codex positive weekly primary is distinct from a partial pair") {
            let weekly = #"{"used_percent":8,"limit_window_seconds":604800,"reset_after_seconds":3600}"#
            for (slots,expected) in [(#""primary_window":\#(weekly),"secondary_window":null"#,true),
                                     (#""secondary_window":\#(weekly)"#,false),
                                     (#""primary_window":\#(weekly),"secondary_window":{}"#,false)] {
                let json = #"{"rate_limit":{"allowed":true,\#(slots)}}"#
                let s = CodexAdapter.parseUsageResponse(data: Data(json.utf8))
                try assertEqual(s.codexWeeklyOnly == true, expected)
                try assertEqual(s.requiredCommonWindows(vendor: "codex").count, expected ? 1 : 2)
            }
        }
        failures += check("parse used_percent → usedFraction") {
            let json = """
            {
              "plan_type": "plus",
              "rate_limit": {
                "primary_window": { "used_percent": 12.5, "reset_at": 1800000000, "limit_window_seconds": 18000 },
                "secondary_window": { "used_percent": 34, "reset_at": 1800100000, "limit_window_seconds": 604800 }
              }
            }
            """
            let snap = CodexAdapter.parseUsageResponse(
                data: Data(json.utf8),
                fetchedAt: Date(timeIntervalSince1970: 0)
            )
            try assertEqual(snap.error, nil as UsageError?)
            try assertEqual(snap.plan, "plus")
            try assertEqual(snap.primary.usedFraction, 0.125, accuracy: 0.0001)
            try assertEqual(snap.secondary?.usedFraction ?? -1, 0.34, accuracy: 0.0001)
            try assertEqual(snap.primary.resetAt?.timeIntervalSince1970 ?? -1, 1_800_000_000, accuracy: 0.001)
            try assertEqual(snap.secondary?.resetAt?.timeIntervalSince1970 ?? -1, 1_800_100_000, accuracy: 0.001)
            try assertEqual(snap.primary.kind, UsageWindowKind.fiveHour)
            try assertEqual(snap.secondary?.kind, UsageWindowKind.weekly)
        }
        failures += check("live pro: weekly primary, null secondary stays nil") {
            // Real 2026 Codex Pro/Plus: primary is 7d (604800s), secondary null.
            let json = """
            {
              "plan_type": "pro",
              "rate_limit": {
                "primary_window": {
                  "used_percent": 5,
                  "limit_window_seconds": 604800,
                  "reset_after_seconds": 491914,
                  "reset_at": 1784952032
                },
                "secondary_window": null
              }
            }
            """
            let snap = CodexAdapter.parseUsageResponse(data: Data(json.utf8))
            try assertEqual(snap.error, nil as UsageError?)
            try assertEqual(snap.primary.usedFraction, 0.05, accuracy: 0.0001)
            try assertEqual(snap.primary.kind, UsageWindowKind.weekly)
            try assertTrue(snap.secondary == nil, "null secondary_window must not become 0% wk")
        }
        failures += check("additional_rate_limits Spark → tertiary ring + short label") {
            let json = """
            {
              "plan_type": "pro",
              "rate_limit": {
                "primary_window": {
                  "used_percent": 4,
                  "limit_window_seconds": 604800,
                  "reset_at": 1786838411
                },
                "secondary_window": null
              },
              "additional_rate_limits": [
                {
                  "limit_name": "GPT-5.3-Codex-Spark",
                  "metered_feature": "codex_bengalfox",
                  "rate_limit": {
                    "primary_window": {
                      "used_percent": 22,
                      "limit_window_seconds": 604800,
                      "reset_after_seconds": 3600
                    }
                  }
                }
              ]
            }
            """
            let fetched = Date(timeIntervalSince1970: 1_700_000_000)
            let snap = CodexAdapter.parseUsageResponse(data: Data(json.utf8), fetchedAt: fetched)
            try assertEqual(snap.primary.usedFraction, 0.04, accuracy: 0.0001)
            try assertTrue(snap.secondary == nil)
            try assertEqual(snap.tertiary?.displayLabel, "Spark")
            try assertEqual(snap.tertiary?.usedFraction ?? -1, 0.22, accuracy: 0.0001)
            try assertEqual(
                snap.tertiary?.resetAt?.timeIntervalSince1970 ?? -1,
                1_700_000_000 + 3600,
                accuracy: 0.001
            )
            try assertEqual(Double(snap.extras.count), 0, accuracy: 0)
        }
        failures += check("reset_after_seconds fallback when reset_at missing") {
            let fetched = Date(timeIntervalSince1970: 1_000)
            let json = """
            {
              "rate_limit": {
                "primary_window": {
                  "used_percent": 10,
                  "limit_window_seconds": 604800,
                  "reset_after_seconds": 120
                }
              }
            }
            """
            let snap = CodexAdapter.parseUsageResponse(data: Data(json.utf8), fetchedAt: fetched)
            try assertEqual(
                snap.primary.resetAt?.timeIntervalSince1970 ?? -1,
                1_120,
                accuracy: 0.001
            )
        }
        failures += check("used_percent in (0,1] is percent not already-normalized") {
            // 0.5 means 0.5% used → 0.005 fraction (not 50%).
            let json = """
            {
              "rate_limit": {
                "primary_window": { "used_percent": 0.5 },
                "secondary_window": { "used_percent": 1 }
              }
            }
            """
            let snap = CodexAdapter.parseUsageResponse(data: Data(json.utf8))
            try assertEqual(snap.primary.usedFraction, 0.005, accuracy: 0.00001)
            try assertEqual(snap.secondary?.usedFraction ?? -1, 0.01, accuracy: 0.00001)
        }
        failures += check("missing windows remain unreported, never a real zero") {
            let json = #"{ "plan_type": "free", "rate_limit": {} }"#
            let snap = CodexAdapter.parseUsageResponse(data: Data(json.utf8))
            try assertEqual(snap.error, nil as UsageError?)
            try assertEqual(snap.primary.usedFraction, 0, accuracy: 0.0001)
            try assertTrue(snap.secondary == nil)
            try assertEqual(snap.plan, "free")
            try assertTrue(!snap.primary.isReported)
            try assertTrue(CodexAdapter.parseWindow(["reset_at": 123]) == nil)
        }
        failures += check("Spark session and weekly windows both survive") {
            let json = #"{"rate_limit":{"primary_window":{"used_percent":3}},"additional_rate_limits":[{"limit_name":"GPT-Codex-Spark","rate_limit":{"primary_window":{"used_percent":0,"limit_window_seconds":18000},"secondary_window":{"used_percent":39,"limit_window_seconds":604800}}}]}"#
            let snap = CodexAdapter.parseUsageResponse(data: Data(json.utf8))
            try assertEqual(snap.tertiary?.displayLabel, "Spark")
            try assertEqual(snap.extras.count, 1)
            try assertEqual(snap.extras.first?.displayLabel, "Spark wk")
            try assertEqual(snap.extras.first?.usedFraction ?? -1, 0.39, accuracy: 0.001)
        }
        failures += check("missing rate_limit → parse error") {
            let snap = CodexAdapter.parseUsageResponse(data: Data("{}".utf8))
            try assertEqual(snap.error, UsageError.parse("missing rate_limit"))
        }
        failures += check("invalid JSON → parse error") {
            let snap = CodexAdapter.parseUsageResponse(data: Data("not-json".utf8))
            try assertEqual(snap.error, UsageError.parse("parse error"))
        }
        failures += check("huge token counters never trap") {
            let window = CodexAdapter.parseWindow(["used_percent": 20, "used_tokens": 1e20, "limit_tokens": "inf"])
            try assertEqual(window?.usedFraction ?? -1, 0.20, accuracy: 0.0001)
            try assertTrue(window?.usedTokens == nil)
        }
        failures += check("clamp used_percent above 100") {
            let json = #"{ "rate_limit": { "primary_window": { "used_percent": 150 } } }"#
            let snap = CodexAdapter.parseUsageResponse(data: Data(json.utf8))
            try assertEqual(snap.primary.usedFraction, 1.0, accuracy: 0.0001)
        }
        failures += check("parse auth.json tokens.access_token") {
            let json = """
            {
              "tokens": {
                "access_token": "at-test",
                "refresh_token": "rt",
                "account_id": "acct-1"
              }
            }
            """
            let creds = CodexAdapter.parseAuthJSON(Data(json.utf8))
            try assertEqual(creds?.accessToken, "at-test")
            try assertEqual(creds?.accountID, "acct-1")
        }
        failures += check("empty access token rejected") {
            let json = #"{"tokens":{"access_token":""}}"#
            try assertTrue(CodexAdapter.parseAuthJSON(Data(json.utf8)) == nil)
        }
        failures += check("missing tokens rejected") {
            let json = #"{"auth_mode":"chatgpt"}"#
            try assertTrue(CodexAdapter.parseAuthJSON(Data(json.utf8)) == nil)
        }
        failures += check("reset credits distinguish zero from missing or invalid data") {
            try assertEqual(CodexAdapter.parseResetCredits(Data(#"{"available_count":3}"#.utf8)), 3)
            try assertEqual(CodexAdapter.parseResetCredits(Data(#"{"available_count":0}"#.utf8)), 0)
            for json in ["{}", #"{"available_count":-1}"#, #"{"available_count":true}"#, #"{"available_count":1.5}"#] {
                try assertTrue(CodexAdapter.parseResetCredits(Data(json.utf8)) == nil)
            }
            let old = CodexAdapter.parseUsageResponse(data: Data(#"{"rate_limit":{}}"#.utf8))
            let roundtrip = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(old))
            try assertTrue(roundtrip.resetCreditsAvailable == nil)
        }
        failures += check("reauth keeps auth.json aside, restored on cancel") {
            let home = FileManager.default.temporaryDirectory
                .appendingPathComponent("dash-island-codex-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: home) }
            let auth = #"{"tokens":{"access_token":"at-old","refresh_token":"rt-old"}}"#
            try Data(auth.utf8).write(to: home.appendingPathComponent("auth.json"))
            let prior = CredentialStore.PriorFiles.stash(CodexAdapter.authFiles(codexHome: home))
            try assertTrue(CodexAdapter.readCredentials(codexHome: home) == nil, "codex login starts signed out")
            prior.restore()
            try assertEqual(CodexAdapter.readCredentials(codexHome: home)?.refreshToken, "rt-old")
        }
        failures += check("registry includes codex") {
            try assertTrue(VendorRegistry.adapter(for: "codex") != nil)
            try assertEqual(VendorRegistry.adapter(for: "codex")?.displayName, "Codex")
            try assertEqual(VendorRegistry.adapter(for: "codex")?.minPollSeconds, 120)
        }
        return failures
    }
}
