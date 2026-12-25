import Foundation

enum AgyAdapterSuite {
    static func run() -> Int {
        print("AgyAdapterSuite")
        var failures = 0

        failures += check("embedded Google client IDs must start with digits") {
            let suffix = ".apps." + "googleusercontent.com"
            let firstID = "1071006060591-abc" + suffix
            let secondID = "884354919052-def" + suffix
            let blob = Data("xxit\(firstID)YY\(secondID)".utf8)
            let ids = AgyAdapter.scanEmbeddedClientIDs(blob)
            try assertEqual(ids.count, 2)
            try assertEqual(ids[0], firstID)
            try assertEqual(ids[1], secondID)
            try assertTrue(!ids.contains(where: { $0.hasPrefix("it") }))
        }

        failures += check("embedded Google client secrets trim packed trailing Go strings to 35 chars") {
            let prefix = "GOCSPX" + "-"
            let real = prefix + String(repeating: "a", count: 28)
            try assertEqual(real.count, 35)
            let blob = Data("prefix\(real)TrailingPackedIdentifier\0".utf8)
            let secrets = AgyAdapter.scanEmbeddedClientSecrets(blob)
            try assertEqual(secrets.first, real)
        }

        failures += check("parse agy usage --json grouped buckets") {
            let json = """
            {
              "status": "SUCCESS",
              "command": {
                "name": "usage",
                "data": {
                  "groups": [
                    {
                      "name": "Gemini Models",
                      "buckets": [
                        {
                          "id": "gemini-weekly",
                          "name": "Weekly Limit Remaining",
                          "window": "weekly",
                          "remaining_fraction": 0.90,
                          "reset_time": "2027-01-01T04:50:41Z"
                        },
                        {
                          "id": "gemini-5h",
                          "name": "Five Hour Limit Remaining",
                          "window": "5h",
                          "remaining_fraction": 0.75,
                          "reset_time": "2026-12-25T09:50:41Z"
                        }
                      ]
                    },
                    {
                      "name": "Claude and GPT models",
                      "buckets": [
                        {
                          "id": "3p-weekly",
                          "name": "Weekly Limit Remaining",
                          "window": "weekly",
                          "remaining_fraction": 1
                        },
                        {
                          "id": "3p-5h",
                          "name": "Five Hour Limit Remaining",
                          "window": "5h",
                          "remaining_fraction": 1
                        }
                      ]
                    }
                  ]
                }
              }
            }
            """
            let snap = AgyAdapter.parseCLIUsageResponse(
                data: Data(json.utf8),
                fetchedAt: Date(timeIntervalSince1970: 0)
            )
            try assertEqual(snap.error, nil as UsageError?)
            try assertEqual(snap.primary.usedFraction, 0.25, accuracy: 0.0001)
            try assertEqual(snap.primary.kind, UsageWindowKind.fiveHour)
            try assertEqual(snap.primary.displayLabel, "Gemini Models 5h")
            try assertEqual(snap.primary.burnModelID, "gemini-5h")
            try assertEqual(snap.secondary?.usedFraction ?? -1, 0.10, accuracy: 0.0001)
            try assertEqual(snap.secondary?.kind, UsageWindowKind.weekly)
            try assertEqual(snap.secondary?.displayLabel, "Gemini Models wk")
            try assertEqual(snap.tertiary?.displayLabel, "Claude and GPT models 5h")
            try assertEqual(snap.extras.count, 1)
            try assertEqual(snap.extras.first?.displayLabel, "Claude and GPT models wk")
        }

        failures += check("agy usage --json omitted remaining_fraction with reset_time is exhausted") {
            let json = """
            {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
              {"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","reset_time":"2026-12-25T09:50:41Z"}]}
            ]}}}
            """
            let snap = AgyAdapter.parseCLIUsageResponse(data: Data(json.utf8))
            try assertEqual(snap.primary.usedFraction, 1.0, accuracy: 0.0001)
            try assertEqual(snap.primary.kind, UsageWindowKind.fiveHour)
        }

        failures += check("classifyCLIUsageFailure maps unsupported, auth, rate-limit, and network errors") {
            let unsupported = AgyAdapter.classifyCLIUsageFailure(
                status: 1, stdout: Data(), stderr: Data("Error: unknown command: usage".utf8)
            )
            guard case .unsupportedCommand = unsupported else {
                throw TestFailure(description: "expected unsupportedCommand")
            }
            let auth = AgyAdapter.classifyCLIUsageFailure(
                status: 1, stdout: Data(), stderr: Data("Error: Please sign in to view account usage.".utf8)
            )
            guard case .snapshot(let authSnap) = auth, authSnap.error == .authRequired else {
                throw TestFailure(description: "expected authRequired")
            }
            let rate = AgyAdapter.classifyCLIUsageFailure(
                status: 1, stdout: Data(), stderr: Data("RESOURCE_EXHAUSTED 429".utf8)
            )
            guard case .snapshot(let rateSnap) = rate, case .rateLimited = rateSnap.error else {
                throw TestFailure(description: "expected rateLimited")
            }
        }

        failures += check("preferFresher picks later expiry across stores") {
            let stale = AgyAdapter.AgyCreds(
                accessToken: "old",
                refreshToken: "rt",
                expiryDate: Date().addingTimeInterval(-3600)
            )
            let live = AgyAdapter.AgyCreds(
                accessToken: "new",
                refreshToken: "rt2",
                expiryDate: Date().addingTimeInterval(3600)
            )
            try assertEqual(AgyAdapter.preferFresher(stale, live)?.accessToken, "new")
            try assertEqual(AgyAdapter.preferFresher(live, stale)?.accessToken, "new")
            try assertEqual(AgyAdapter.preferFresher(stale, nil)?.accessToken, "old")
        }

        failures += check("parse nested antigravity-oauth-token JSON") {
            let json = """
            {"token":{"access_token":"ya29.t","token_type":"Bearer","refresh_token":"1//r","expiry":"2026-08-25T16:57:23Z"},"auth_method":"consumer"}
            """
            let creds = AgyAdapter.parseKeychainBlob(Data(json.utf8))
            try assertEqual(creds?.accessToken, "ya29.t")
            try assertTrue(creds?.expiryDate != nil)
        }

        failures += check("parse go-keyring-base64 keychain blob") {
            let inner = """
            {"token":{"access_token":"ya29.t","token_type":"Bearer","refresh_token":"1//r","expiry":"2026-08-19T22:50:03Z"},"auth_method":"consumer"}
            """
            let b64 = Data(inner.utf8).base64EncodedString()
            let blob = Data("go-keyring-base64:\(b64)".utf8)
            let creds = AgyAdapter.parseKeychainBlob(blob)
            try assertEqual(creds?.accessToken, "ya29.t")
            try assertEqual(creds?.refreshToken, "1//r")
        }

        failures += check("parse oauth_creds.json") {
            let json = """
            {"access_token":"ya29.a","refresh_token":"1//r","expiry_date":1780000000000}
            """
            let creds = AgyAdapter.parseOAuthCredsJSON(Data(json.utf8))
            try assertTrue(creds != nil)
            try assertEqual(creds?.accessToken, "ya29.a")
            try assertEqual(creds?.refreshToken, "1//r")
        }

        failures += check("parse fetchAvailableModels quotas") {
            let json = """
            {
              "models": {
                "gemini-2.5-pro": {
                  "displayName": "Pro",
                  "quotaInfo": {
                    "remainingFraction": 0.6,
                    "resetTime": "2026-08-18T12:00:00Z",
                    "windowLabel": "daily"
                  }
                },
                "gemini-2.5-flash": {
                  "displayName": "Flash",
                  "weeklyQuotaInfo": {
                    "remainingFraction": 0.2,
                    "resetTime": "2026-08-25T12:00:00Z",
                    "windowId": "WINDOW_WEEKLY"
                  }
                }
              }
            }
            """
            let snap = AgyAdapter.parseAvailableModelsResponse(
                data: Data(json.utf8),
                fetchedAt: Date(timeIntervalSince1970: 0)
            )
            try assertEqual(snap.error, nil as UsageError?)
            // Flash weekly used 0.8 is more constrained than Pro daily 0.4
            try assertEqual(snap.primary.usedFraction, 0.8, accuracy: 0.0001)
            try assertEqual(snap.primary.kind, UsageWindowKind.weekly)
            try assertTrue(snap.secondary != nil || snap.tertiary != nil || !snap.extras.isEmpty)
        }

        failures += check("invalid JSON → parse error") {
            let snap = AgyAdapter.parseAvailableModelsResponse(data: Data("not-json".utf8))
            try assertTrue(snap.error != nil)
        }

        failures += check("no quotas are not reported, never a real 0%") {
            let snap = AgyAdapter.parseAvailableModelsResponse(data: Data(#"{"models":{}}"#.utf8))
            try assertEqual(snap.error, nil as UsageError?)
            try assertTrue(!snap.primary.isReported)
        }

        failures += check("models with matching usage and resets stay independently selectable") {
            let json = """
            {"models":{
                "pro":{"displayName":"Pro","quotaInfo":{"remainingFraction":0.8,"resetTime":"2026-08-18T12:00:00Z"}},
                "flash":{"displayName":"Flash","quotaInfo":{"remainingFraction":0.8,"resetTime":"2026-08-18T12:00:00Z"}}
            }}
            """
            let result = AgyAdapter.parseAvailableModelsResponse(data: Data(json.utf8))
            try assertEqual(result.scopes(for: "agy").map(\.scopeName).sorted(), ["Flash", "Pro"])
        }

        failures += check("identical display names preserve distinct model IDs for the burn needle") {
            let json = """
            {"models":{
                "a":{"displayName":"Shared","quotaInfo":{"remainingFraction":0.8}},
                "b":{"displayName":"Shared","quotaInfo":{"remainingFraction":0.2}}
            }}
            """
            let result = AgyAdapter.parseAvailableModelsResponse(data: Data(json.utf8))
            try assertEqual(result.primary.scopeName, "Shared")
            try assertEqual(result.primary.burnModelID, "b")
        }

        failures += check("daily or unlabeled quota is not a 5h window") {
            let json = """
            {"models":{
              "a":{"quotaInfo":{"remainingFraction":0.5,"windowLabel":"daily"}},
              "b":{"quotaInfo":{"remainingFraction":0.9}}
            }}
            """
            let snap = AgyAdapter.parseAvailableModelsResponse(data: Data(json.utf8))
            try assertEqual(snap.primary.kind, UsageWindowKind.unknown)
            try assertTrue(snap.secondary?.kind != .fiveHour && snap.tertiary?.kind != .fiveHour)
        }

        failures += check("omitted remainingFraction with a reset time is exhausted") {
            // proto3 JSON drops zero values: the empty model is the important one.
            let json = """
            {"models":{"pro":{"displayName":"Pro","quotaInfo":{"resetTime":"2026-08-18T12:00:00Z"}},
                       "flash":{"quotaInfo":{}}}}
            """
            let snap = AgyAdapter.parseAvailableModelsResponse(data: Data(json.utf8))
            try assertEqual(snap.primary.usedFraction, 1.0, accuracy: 0.0001)
            try assertEqual(snap.primary.displayLabel, "Pro")
            try assertTrue(snap.secondary == nil && snap.tertiary == nil, "no reading → no ring")
        }

        failures += check("reauth rejects leftover access or refresh") {
            let leftover = AgyAdapter.AgyCreds(
                accessToken: "old-access",
                refreshToken: "rt",
                expiryDate: Date().addingTimeInterval(3600)
            )
            try assertTrue(!AgyAdapter.isAcceptableLogin(leftover, priorAccessToken: "old-access"))
            let rotatedAccess = AgyAdapter.AgyCreds(
                accessToken: "new-access",
                refreshToken: "rt",
                expiryDate: Date().addingTimeInterval(3600)
            )
            try assertTrue(
                !AgyAdapter.isAcceptableLogin(
                    rotatedAccess,
                    priorAccessToken: "old-access",
                    priorRefreshToken: "rt"
                )
            )
            let bothNew = AgyAdapter.AgyCreds(
                accessToken: "new-access",
                refreshToken: "new-rt",
                expiryDate: Date().addingTimeInterval(3600)
            )
            try assertTrue(
                AgyAdapter.isAcceptableLogin(
                    bothNew,
                    priorAccessToken: "old-access",
                    priorRefreshToken: "rt"
                )
            )
        }

        failures += check("usage smoke decision") {
            let ok = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0.1, kind: .fiveHour),
                plan: "agy",
                fetchedAt: Date()
            )
            try assertEqual(AgyAdapter.usageSmokeDecision(ok), AgyAdapter.UsageSmokeDecision.pass)
            try assertEqual(
                AgyAdapter.usageSmokeDecision(
                    UsageSnapshot(
                        primary: WindowUsage(usedFraction: 0, kind: .unknown),
                        fetchedAt: Date(),
                        error: .authRequired
                    )
                ),
                AgyAdapter.UsageSmokeDecision.reject
            )
        }

        failures += check("clearManagedCredentials deletes file and last-good") {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            try AgyAdapter.persistCredentialsFile(
                AgyAdapter.AgyCreds(
                    accessToken: "tok",
                    refreshToken: "rt",
                    expiryDate: Date().addingTimeInterval(3600)
                ),
                home: dir
            )
            try assertTrue(AgyAdapter.readCredentials(home: dir) != nil)
            let lastGood = CredentialStore.lastGoodUsageURL(inDirectory: dir)
            let snap = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0.2, kind: .fiveHour),
                plan: "agy",
                fetchedAt: Date()
            )
            try assertTrue(UsageOrchestrator.saveLastGood(snap, to: lastGood))
            AgyAdapter.clearManagedCredentials(home: dir)
            try assertTrue(AgyAdapter.readCredentials(home: dir) == nil)
            try assertTrue(!FileManager.default.fileExists(atPath: lastGood.path))
        }

        failures += check("expired harvest is not treated as a fresh login") {
            let expired = AgyAdapter.AgyCreds(
                accessToken: "ya29.old",
                refreshToken: "rt",
                expiryDate: Date().addingTimeInterval(-60)
            )
            try assertTrue(!AgyAdapter.isFresh(expired))
            let live = AgyAdapter.AgyCreds(
                accessToken: "ya29.new",
                refreshToken: "rt",
                expiryDate: Date().addingTimeInterval(3600)
            )
            try assertTrue(AgyAdapter.isFresh(live))
        }

        failures += check("registry includes agy and still includes codex") {
            try assertTrue(VendorRegistry.adapter(for: "agy")?.id == "agy")
            try assertTrue(VendorRegistry.adapter(for: "codex")?.id == "codex")
            try assertTrue(VendorRegistry.adapter(for: "gemini") == nil)
        }

        return failures
    }

    /// Login wait: `agy` in Terminal writes its token file into the managed HOME.
    static func runLogin() async -> Int {
        print("AgyAdapterSuite (login)")
        var failures = 0

        failures += await checkAsync("login wait accepts the new session agy writes") {
            let home = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: home) }
            let writer = Task {
                try await Task.sleep(nanoseconds: 150_000_000)
                try writeCLIToken(home: home, access: "ya29.new", refresh: "1//new")
            }
            let creds = try await AgyAdapter.waitForLogin(
                home: home,
                priorAccessToken: nil,
                priorRefreshToken: nil,
                timeout: 5,
                pollNanos: 50_000_000
            )
            try await writer.value
            try assertEqual(creds.accessToken, "ya29.new")
        }

        failures += await checkAsync("login wait accepts the unified session token file agy writes") {
            let home = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: home) }
            let writer = Task {
                try await Task.sleep(nanoseconds: 150_000_000)
                try writeUnifiedCLIToken(home: home, access: "ya29.unified", refresh: "1//unified")
            }
            let creds = try await AgyAdapter.waitForLogin(
                home: home,
                priorAccessToken: nil,
                priorRefreshToken: nil,
                timeout: 5,
                pollNanos: 50_000_000
            )
            try await writer.value
            try assertEqual(creds.accessToken, "ya29.unified")
            try assertEqual(creds.refreshToken, "1//unified")
        }

        failures += await checkAsync("login wait returns the new token at deadline even if agy login stays alive") {
            let home = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: home) }
            let pidFile = home.appendingPathComponent(".dash-island-agy-login.pid")
            try "\(ProcessInfo.processInfo.processIdentifier)\n".write(
                to: pidFile,
                atomically: true,
                encoding: .utf8
            )
            try writeUnifiedCLIToken(home: home, access: "ya29.alive", refresh: "1//alive")
            let creds = try await AgyAdapter.waitForLogin(
                home: home,
                priorAccessToken: nil,
                priorRefreshToken: nil,
                timeout: 0.2,
                pollNanos: 50_000_000
            )
            try assertEqual(creds.accessToken, "ya29.alive")
            try assertEqual(creds.refreshToken, "1//alive")
        }

        failures += await checkAsync("reauth login wait never accepts the unchanged session") {
            let home = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: home) }
            try writeCLIToken(home: home, access: "ya29.old", refresh: "1//old")
            var timedOut = false
            do {
                _ = try await AgyAdapter.waitForLogin(
                    home: home,
                    priorAccessToken: "ya29.old",
                    priorRefreshToken: "1//old",
                    timeout: 0.3,
                    pollNanos: 50_000_000
                )
            } catch AgyAdapterError.loginTimeout {
                timedOut = true
            }
            try assertTrue(timedOut, "old session must not finish a reauth")
        }

        // Reauth keeps the session only on `.failed`. A refused client is not a
        // busy host: no retry fixes it, so reauth must go on to sign-in.
        failures += await checkAsync("a refused OAuth client is not a busy token host") {
            let dummyID = "1-a" + ".apps." + "googleusercontent.com"
            let refused = await StubHTTP.with(status: 401, body: #"{"error":"invalid_client"}"#) {
                await AgyAdapter.refreshAccessToken("1//r", ids: [dummyID], secrets: ["s"])
            }
            try assertEqual(refused, .clientRejected)
            let unauthorized = await StubHTTP.with(status: 400, body: #"{"error":"unauthorized_client"}"#) {
                await AgyAdapter.refreshAccessToken("1//r", ids: ["1-a", "2-b"], secrets: ["s", "t"])
            }
            try assertEqual(unauthorized, .clientRejected)
            let none = await AgyAdapter.refreshAccessToken("1//r", ids: [], secrets: [])
            try assertEqual(none, .clientRejected)
            let busy = await StubHTTP.with(status: 503, body: "") {
                await AgyAdapter.refreshAccessToken("1//r", ids: ["1-a"], secrets: ["s"])
            }
            try assertEqual(busy, .failed)
            let dead = await StubHTTP.with(status: 400, body: #"{"error":"invalid_grant"}"#) {
                await AgyAdapter.refreshAccessToken("1//r", ids: ["1-a"], secrets: ["s"])
            }
            try assertEqual(dead, .invalidGrant)
        }

        // Timeout ends the Terminal `agy`; a failed Add deletes the folder.
        failures += check("login timeout copy names only steps that still exist") {
            let add = AgyAdapterError.loginTimeout(reauth: false).errorDescription ?? ""
            let reauth = AgyAdapterError.loginTimeout(reauth: true).errorDescription ?? ""
            for text in [add, reauth] {
                try assertTrue(!text.contains("HOME="), "names a folder that may be gone: \(text)")
                try assertTrue(!text.contains("Terminal"), "the Terminal login was ended: \(text)")
            }
            try assertTrue(add.contains("not added"), add)
            try assertTrue(reauth.contains("Sign in again"), reauth)
            let mapped = AgyAdapter.reauthError(AgyAdapterError.loginTimeout(reauth: false))
            try assertEqual(mapped as? AgyAdapterError, .loginTimeout(reauth: true))
            try assertTrue(AgyAdapter.reauthError(CancellationError()) is CancellationError)
        }

        failures += check("reauth moves every session file aside so agy starts signed out") {
            let home = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: home) }
            try writeCLIToken(home: home, access: "ya29.old", refresh: "1//old")
            try writeUnifiedCLIToken(home: home, access: "ya29.old-u", refresh: "1//old-u")
            let unifiedFlag = home.appendingPathComponent(".gemini/antigravity-unified-session")
            try Data().write(to: unifiedFlag)
            try AgyAdapter.persistCredentialsFile(
                AgyAdapter.AgyCreds(accessToken: "ya29.old-json", refreshToken: "1//old-json", expiryDate: nil),
                home: home
            )
            let legacyPath = home.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token")
            let unifiedPath = home.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token-unified")
            let prior = CredentialStore.PriorFiles.stash(AgyAdapter.sessionFiles(home: home))
            try assertTrue(AgyAdapter.readCredentials(home: home) == nil)
            try assertTrue(!FileManager.default.fileExists(atPath: legacyPath.path))
            try assertTrue(!FileManager.default.fileExists(atPath: unifiedPath.path))
            try assertTrue(!FileManager.default.fileExists(atPath: unifiedFlag.path))
            try assertTrue(AgyAdapter.readOAuthCredsJSONFile(home: home) == nil)
            prior.restore()
            let restoredLegacy = AgyAdapter.parseKeychainBlob(try Data(contentsOf: legacyPath))
            let restoredUnified = AgyAdapter.parseKeychainBlob(try Data(contentsOf: unifiedPath))
            let restoredJSON = AgyAdapter.readOAuthCredsJSONFile(home: home)
            try assertEqual(restoredLegacy?.accessToken, "ya29.old")
            try assertEqual(restoredLegacy?.refreshToken, "1//old")
            try assertEqual(restoredUnified?.accessToken, "ya29.old-u")
            try assertEqual(restoredUnified?.refreshToken, "1//old-u")
            try assertEqual(restoredJSON?.accessToken, "ya29.old-json")
            try assertEqual(restoredJSON?.refreshToken, "1//old-json")
            try assertTrue(FileManager.default.fileExists(atPath: unifiedFlag.path))
        }

        return failures
    }

    private static func writeCLIToken(home: URL, access: String, refresh: String) throws {
        let dir = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let json = #"{"token":{"access_token":"\#(access)","refresh_token":"\#(refresh)","expiry":"\#(expiry)"}}"#
        try Data(json.utf8).write(to: dir.appendingPathComponent("antigravity-oauth-token"))
    }

    private static func writeUnifiedCLIToken(home: URL, access: String, refresh: String) throws {
        let dir = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let json = #"{"token":{"access_token":"\#(access)","refresh_token":"\#(refresh)","expiry":"\#(expiry)"},"auth_method":"consumer","unified":true}"#
        try Data(json.utf8).write(to: dir.appendingPathComponent("antigravity-oauth-token-unified"))
    }

    private static func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dash-island-agy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
