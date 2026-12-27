import Foundation

enum TokenHostSuite {
    static func run() async -> Int {
        print("TokenHostSuite")
        var failures = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func body(_ s: String) -> Data { Data(s.utf8) }

        failures += check("token host 429 and 5xx are soft, with a capped retry") {
            try assertEqual(
                TokenHostFailure.classify(status: 429, body: Data(), retryAfter: "120", now: now),
                .unavailable(retryAt: now.addingTimeInterval(120))
            )
            try assertEqual(
                TokenHostFailure.classify(status: 429, body: Data(), retryAfter: "86400", now: now),
                .unavailable(retryAt: now.addingTimeInterval(TokenHostFailure.maxQuiet))
            )
            try assertEqual(
                TokenHostFailure.classify(status: 429, body: body("invalid_grant"), retryAfter: nil, now: now),
                .unavailable(retryAt: now.addingTimeInterval(TokenHostFailure.maxQuiet))
            )
            try assertEqual(
                TokenHostFailure.classify(status: 503, body: Data(), retryAfter: nil, now: now),
                .unavailable(retryAt: nil)
            )
            try assertEqual(
                TokenHostFailure.classify(status: 400, body: body("<html>not found</html>"), retryAfter: nil),
                .unavailable(retryAt: nil)
            )
        }

        failures += check("only a spent or revoked grant is rejected") {
            try assertEqual(
                TokenHostFailure.classify(status: 400, body: body(#"{"error":"invalid_grant"}"#), retryAfter: nil),
                .rejected
            )
            try assertEqual(
                TokenHostFailure.classify(
                    status: 401,
                    body: body(#"{"error":{"code":"refresh_token_reused"}}"#),
                    retryAfter: nil
                ),
                .rejected
            )
            try assertEqual(
                TokenHostFailure.classify(status: 401, body: body(#"{"error":"invalid_client"}"#), retryAfter: nil),
                .badClient
            )
        }

        failures += check("quiet snapshot stays soft and carries the retry time") {
            let retry = now.addingTimeInterval(600)
            for status in [nil, 429, 503] as [Int?] {
                let snap = TokenHostFailure.quietSnapshot(
                    message: TokenHostFailure.quietMessage(status: status),
                    retryAt: retry,
                    fetchedAt: now
                )
                guard let error = snap.error else { throw TestFailure(description: "no error") }
                try assertEqual(UsageSnapshotMerge.failureKind(error), .soft)
                try assertEqual(UsageOrchestrator.caption(for: error, vendorID: "grok"), "token quiet")
                try assertEqual(snap.retryAt, retry)
            }
        }

        failures += await checkInTempDirAsync("Grok token host 429 is a soft quiet, not a usage 429") { home in
            try writeGrokLogin(in: home)
            let outcome = await StubHTTP.with(status: 429, body: "", headers: ["Retry-After": "60"]) {
                await GrokAdapter.refreshManagedSession(grokHome: home)
            }
            guard case .unavailable(let message, let retryAt) = outcome else {
                throw TestFailure(description: "expected soft unavailable, got \(outcome)")
            }
            try assertTrue(message.contains("token quiet"))
            try assertTrue(retryAt != nil, "429 carries a retry time")
        }

        failures += await checkInTempDirAsync("Grok 401 without invalid_grant keeps the session") { home in
            try writeGrokLogin(in: home)
            let outcome = await StubHTTP.with(status: 401, body: "<html>edge</html>") {
                await GrokAdapter.refreshManagedSession(grokHome: home)
            }
            guard case .unavailable = outcome else {
                throw TestFailure(description: "expected soft unavailable, got \(outcome)")
            }
            let dead = await StubHTTP.with(status: 400, body: #"{"error":"invalid_grant"}"#) {
                await GrokAdapter.refreshManagedSession(grokHome: home)
            }
            try assertEqual(dead, .rejected)
        }

        failures += await checkInTempDirAsync("Codex forced refresh on a busy token host is soft, not reconnect") { home in
            try writeCodexLogin(in: home)
            for status in [429, 502] {
                let outcome = await StubHTTP.with(status: status, body: "") {
                    await CodexAdapter.refreshManagedCredentials(codexHome: home, force: true)
                }
                guard case .unavailable = outcome else {
                    throw TestFailure(description: "HTTP \(status): expected soft unavailable, got \(outcome)")
                }
            }
            let dead = await StubHTTP.with(status: 401, body: #"{"error":{"code":"refresh_token_expired"}}"#) {
                await CodexAdapter.refreshManagedCredentials(codexHome: home, force: true)
            }
            try assertEqual(dead, .rejected)
        }

        failures += await checkInTempDirAsync("rotated tokens that fail to land on disk are not a success") { root in
            let fresh = #"{"access_token":"at-new","refresh_token":"rt-new","expires_in":3600}"#
            let grok = root.appendingPathComponent("grok"), codex = root.appendingPathComponent("codex")
            defer { for dir in [grok, codex] { removeTempDir(dir) } }
            try writeGrokLogin(in: grok)
            try writeCodexLogin(in: codex)
            for dir in [grok, codex] { try setMode(0o500, dir) }
            let grokOutcome = await StubHTTP.with(status: 200, body: fresh) {
                await GrokAdapter.refreshManagedSession(grokHome: grok)
            }
            guard case .unavailable(let grokMessage, _) = grokOutcome else {
                throw TestFailure(description: "Grok: expected unavailable, got \(grokOutcome)")
            }
            try assertTrue(grokMessage.contains("credential write failed"))
            let codexOutcome = await StubHTTP.with(status: 200, body: fresh) {
                await CodexAdapter.refreshManagedCredentials(codexHome: codex, force: true)
            }
            guard case .unavailable(let codexMessage, _) = codexOutcome else {
                throw TestFailure(description: "Codex: expected unavailable, got \(codexOutcome)")
            }
            try assertTrue(codexMessage.contains("credential write failed"))
        }

        return failures
    }
}
