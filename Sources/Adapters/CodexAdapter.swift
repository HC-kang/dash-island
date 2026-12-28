import Foundation

/// OpenAI Codex / ChatGPT usage via `/backend-api/wham/usage`.
///
/// **Credentials:** per-account folder under Application Support
/// (`accounts/<uuid>/` as `CODEX_HOME`). Auth lives at `$CODEX_HOME/auth.json`
/// (`tokens.access_token`). We refresh it via auth.openai.com and write the
/// rotated tokens back (`refreshManagedCredentials`).
struct CodexAdapter: VendorAdapter {
    let id: VendorID = "codex"
    let displayName = "Codex"
    /// Gentler than Claude; endpoint is rarely rate-limited but stay polite.
    let minPollSeconds = 120

    private static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    /// OpenAI Auth0-style token endpoint used by Codex CLI.
    private static let oauthTokenURL = URL(string: "https://auth.openai.com/oauth/token")!
    /// Public Codex / ChatGPT app client id (from id_token `aud`).
    private static let oauthClientID = "app_EMoamEEZ73f0CkXaXp7hrann"

    static let cli = VendorCLI(
        name: "Codex",
        product: "Codex CLI",
        binary: "codex",
        folders: ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.npm-global/bin", "~/.bun/bin"],
        // Codex resolves config + auth under CODEX_HOME (default ~/.codex).
        homeVariable: "CODEX_HOME",
        loginArguments: ["login"],
        // Env API keys bypass the file-based ChatGPT OAuth login.
        blockedKeys: ["OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN"],
        noSessionCopy: "Codex login finished but no auth.json was found. Run:"
    )

    // MARK: VendorAdapter

    func beginAdd() async throws -> AddAccountResult {
        try await addAccount { dir, short in
            try await runLogin(codexHome: dir)
            // Plan lives on the usage endpoint, not auth.json — label is vendor + short ref.
            return "Codex \(short)"
        }
    }

    func reauthenticate(_ ref: CredentialRef) async throws -> CredentialRef {
        try await signInAgain(ref, expectedIdentity: nil)
    }

    func signInAgain(_ ref: CredentialRef, expectedIdentity: String?) async throws -> CredentialRef {
        let dir = try CredentialStore.createDirectory(for: ref)
        let priorToken = Self.readCredentials(codexHome: dir)?.accessToken
        try await replaceSession(files: Self.authFiles(codexHome: dir)) {
            try await runLogin(codexHome: dir, priorToken: priorToken)
            if let expectedIdentity, CodexAppServer.localID(dir) != expectedIdentity {
                throw CodexAppServer.Failure.identity
            }
        }
        return ref
    }

    func fetchUsage(_ ref: CredentialRef) async -> UsageSnapshot {
        await Self.fetchUsage(codexHome: CredentialStore.directoryURL(for: ref))
    }

    /// One poll of a managed folder. Tests call it with a temp folder.
    static func fetchUsage(codexHome dir: URL) async -> UsageSnapshot {
        let now = Date()
        let ref = dir.lastPathComponent
        guard var creds = Self.readCredentials(codexHome: dir) else {
            return Self.errorSnapshot(.authRequired, fetchedAt: now)
        }
        // Managed CODEX_HOME tokens — refresh before usage (no-op within 45m of
        // the last one). Any failure keeps the current access: the probe decides.
        var quiet: UsageSnapshot?
        var refreshDead = false
        switch await Self.refreshManagedCredentials(codexHome: dir, knownRefreshToken: creds.refreshToken) {
        case .success(let refreshed):
            if refreshed.accessToken != creds.accessToken {
                Log.auth.info("refresh vendor=codex outcome=ok ref=\(ref.short)")
            }
            creds = refreshed
        case .unavailable(let message, let retryAt):
            quiet = TokenHostFailure.quietSnapshot(message: message, retryAt: retryAt, fetchedAt: now)
        case .rejected:
            refreshDead = true
        case .skipped:
            break
        }
        var snap = await Self.probeUsage(
            token: creds.accessToken,
            accountID: creds.accountID,
            fetchedAt: now
        )
        guard case .authRequired = snap.error, !refreshDead else { return snap }
        // A busy token host is not a dead login: soft quiet, never red "reconnect".
        if let quiet { return quiet }
        switch await Self.refreshManagedCredentials(
            codexHome: dir, force: true, knownRefreshToken: creds.refreshToken
        ) {
        case .success(let refreshed):
            snap = await Self.probeUsage(
                token: refreshed.accessToken,
                accountID: refreshed.accountID,
                fetchedAt: Date()
            )
            if snap.error == nil {
                Log.auth.info("refresh vendor=codex outcome=ok trigger=reactive ref=\(ref.short)")
            }
        case .unavailable(let message, let retryAt):
            snap = TokenHostFailure.quietSnapshot(message: message, retryAt: retryAt, fetchedAt: Date())
        case .rejected, .skipped:
            break
        }
        return snap
    }

    // MARK: - Login (managed CODEX_HOME)

    /// `$CODEX_HOME/auth.json`, plus the nested copy a HOME-isolated login writes.
    static func authFiles(codexHome: URL) -> [URL] {
        CredentialStore.authFiles(in: codexHome, nested: ".codex")
    }

    static func clearManagedCredentials(codexHome: URL) {
        CredentialStore.removeSession(authFiles(codexHome: codexHome), in: codexHome, vendor: "codex")
    }

    /// `priorToken` is never accepted as the new login's result.
    private func runLogin(codexHome: URL, priorToken: String? = nil) async throws {
        #if ISLAND_PREVIEW
        let environment = CodexAppServer.environment(home: codexHome)
        let folder: URL? = codexHome
        #else
        let environment = Self.cli.environment(home: codexHome)
        let folder: URL? = nil
        #endif
        try await Self.cli.signIn(home: codexHome, environment: environment, currentDirectory: folder) { _ in
            guard let creds = Self.readCredentials(codexHome: codexHome) else { return false }
            return Self.isAcceptableLogin(creds, priorAccessToken: priorToken)
        }
        _ = try Self.cli.require(Self.readCredentials(codexHome: codexHome), home: codexHome)
    }

    // MARK: - Credential read

    struct CodexCreds: Equatable {
        var accessToken: String
        var refreshToken: String?
        var accountID: String?
        /// Path of the auth.json we read (for write-back after refresh).
        var filePath: URL? = nil
    }

    /// Prefer `$CODEX_HOME/auth.json`; fall back to nested `.codex/auth.json`
    /// if login was done with HOME=managed instead of CODEX_HOME.
    static func readCredentials(codexHome: URL) -> CodexCreds? {
        firstSession(in: authFiles(codexHome: codexHome), parse: parseAuthJSON, file: \.filePath)
    }

    /// Decode Codex `auth.json` (`tokens.access_token`, optional `tokens.account_id`).
    static func parseAuthJSON(_ data: Data) -> CodexCreds? {
        guard let tokens = data.jsonObject?["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String,
              !access.isEmpty
        else { return nil }
        let refresh = tokens["refresh_token"] as? String
        return CodexCreds(
            accessToken: access,
            refreshToken: (refresh?.isEmpty == false) ? refresh : nil,
            accountID: tokens["account_id"] as? String
        )
    }

    typealias RefreshOutcome = TokenRefreshOutcome<CodexCreds>

    /// Refresh managed auth.json. Without `force`, skip the POST while the last
    /// refresh is under 45 minutes old (Codex does not always store expiry).
    /// `knownRefreshToken` is the one the caller read: a different one in the
    /// file means `codex` (account-cli) rotated it, so adopt and skip the POST.
    static func refreshManagedCredentials(
        codexHome: URL,
        force: Bool = false,
        knownRefreshToken: String? = nil
    ) async -> RefreshOutcome {
        guard let lock = await CredentialStore.acquireRefreshLock(in: codexHome) else {
            return .unavailable("token quiet — refresh busy", retryAt: nil)
        }
        defer { lock.release() }
        guard let creds = readCredentials(codexHome: codexHome),
              let refresh = creds.refreshToken, !refresh.isEmpty,
              let path = creds.filePath,
              let existing = try? Data(contentsOf: path)
        else { return .skipped }
        if let knownRefreshToken, refresh != knownRefreshToken {
            Log.auth.info("refresh vendor=codex outcome=adopted ref=\(codexHome.lastPathComponent.short)")
            return .success(creds)
        }

        // Without force, skip network if last_refresh is very recent (< 30m)
        // and access token still works often enough — but we can't know without
        // probing. Always refresh when force; otherwise refresh if last_refresh
        // older than 45 minutes when present.
        if !force,
           let last = existing.jsonObject?["last_refresh"] as? String,
           let at = JSONDate().iso(last),
           Date().timeIntervalSince(at) < 45 * 60
        {
            return .success(creds)
        }

        let request = TokenHost.request(oauthTokenURL, body: TokenHost.form([
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": oauthClientID,
        ]))
        return await TokenHost.refresh(request, vendor: "codex", file: path) { answer in
            guard let updated = applyRefreshedToken(existingJSON: existing, responseJSON: answer) else { return nil }
            var next = parseAuthJSON(updated) ?? creds
            next.filePath = path
            return (updated, next)
        }
    }

    /// Merge OpenAI token response into auth.json. Exposed for tests.
    static func applyRefreshedToken(existingJSON: Data, responseJSON: Data, now: Date = Date()) -> Data? {
        guard var root = existingJSON.jsonObject,
              var tokens = root["tokens"] as? [String: Any],
              let resp = responseJSON.jsonObject,
              let access = resp["access_token"] as? String,
              !access.isEmpty
        else { return nil }
        tokens["access_token"] = access
        if let idToken = resp["id_token"] as? String, !idToken.isEmpty {
            tokens["id_token"] = idToken
        }
        if let newRefresh = resp["refresh_token"] as? String, !newRefresh.isEmpty {
            tokens["refresh_token"] = newRefresh
        }
        root["tokens"] = tokens
        root["last_refresh"] = JSONDate().string(now)
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: - Usage HTTP

    static func accountRequest(url: URL, token: String, accountID: String?) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let accountID, !accountID.isEmpty {
            req.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        return req
    }

    static func probeUsage(token: String, accountID: String?, fetchedAt: Date) async -> UsageSnapshot {
        let data: Data
        switch await usageBody(accountRequest(url: usageURL, token: token, accountID: accountID)) {
        case .success(let body): data = body
        case .failure(let error): return errorSnapshot(error, fetchedAt: fetchedAt)
        }
        var snapshot = parseUsageResponse(data: data, fetchedAt: fetchedAt)
        if snapshot.error == nil {
            // Same account headers; a reset-credit failure must not hide quota.
            var req = accountRequest(url: resetCreditsURL, token: token, accountID: accountID)
            req.timeoutInterval = 5
            if let (credits, response) = try? await URLSession.shared.data(for: req),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                snapshot.resetCreditsAvailable = parseResetCredits(credits)
            }
        }
        return snapshot
    }

    static func parseResetCredits(_ data: Data) -> Int? {
        struct Response: Decodable { let available_count: Int }
        guard let count = try? JSONDecoder().decode(Response.self, from: data).available_count,
              count >= 0 else { return nil }
        return count
    }

    /// Parse `/wham/usage` JSON → snapshot. Exposed for unit tests.
    ///
    /// Live Codex Pro/Plus often ships a **weekly** `primary_window`
    /// (`limit_window_seconds` = 604800) and a null `secondary_window` —
    /// not a 5h + week pair. Kind is derived from `limit_window_seconds`.
    /// Model-scoped rows under `additional_rate_limits` (e.g. Spark) become
    /// the tertiary ring + hover extras.
    static func parseUsageResponse(data: Data, fetchedAt: Date = Date()) -> UsageSnapshot {
        guard let obj = data.jsonObject else {
            return errorSnapshot(.parse("parse error"), fetchedAt: fetchedAt)
        }
        guard let rateLimit = obj["rate_limit"] as? [String: Any] else {
            return errorSnapshot(.parse("missing rate_limit"), fetchedAt: fetchedAt)
        }
        let first = parseWindow(rateLimit["primary_window"], fetchedAt: fetchedAt)
        let second = parseWindow(rateLimit["secondary_window"], fetchedAt: fetchedAt)
        var primary = first ?? second
            ?? WindowUsage(usedFraction: 0, kind: .unknown)
        if first == nil && second == nil { primary.reported = false }
        // Null / missing secondary must stay nil — do not invent a 0% week.
        let secondary = first == nil ? nil : second
        let scoped = parseAdditionalRateLimits(obj["additional_rate_limits"], fetchedAt: fetchedAt)
        let tertiary = UsageRingLayout.preferredTertiary(from: scoped)
        let extras = UsageRingLayout.remainingExtras(extras: scoped, tertiary: tertiary)
        let plan = obj["plan_type"] as? String
        let allowed = accessDecision(rateLimit)
        // A single measured week in the primary slot is distinct from
        // falling back to the week after losing a session measurement.
        let weeklyOnly = first?.kind == .weekly &&
            (rateLimit["secondary_window"] == nil || rateLimit["secondary_window"] is NSNull) &&
            (rateLimit["primary_window"] as? [String: Any])?["limit_window_seconds"] as? Int == 604800 &&
            allowed == true
        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            tertiary: tertiary,
            extras: extras,
            plan: plan,
            fetchedAt: fetchedAt,
            error: nil,
            ordinaryUsageAllowed: allowed,
            codexWeeklyOnly: weeklyOnly ? true : nil
        )
    }

    private static func accessDecision(_ limit: [String: Any]) -> Bool? {
        func flag(_ key: String) -> Bool? {
            guard let value = limit[key] as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
            return value.boolValue
        }
        if flag("allowed") == false || flag("limit_reached") == true { return false }
        if limit["limit_reached"] != nil && flag("limit_reached") == nil { return false }
        if limit["allowed"] != nil && flag("allowed") == nil { return false }
        return flag("allowed")
    }

    /// Model-specific quotas (Spark / bengalfox, …) from `additional_rate_limits[]`.
    static func parseAdditionalRateLimits(_ raw: Any?, fetchedAt: Date = Date()) -> [WindowUsage] {
        var out: [WindowUsage] = []
        var seen = Set<String>()
        for d in jsonObjects(raw) {
            let name = (d["limit_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let name, !name.isEmpty else { continue }
            let rl = d["rate_limit"] as? [String: Any]
            for slot in ["primary_window", "secondary_window"] {
                guard var window = parseWindow(rl?[slot] ?? d[slot], fetchedAt: fetchedAt) else { continue }
                let key = "\(name.lowercased()):\(window.kind.rawValue)"
                guard seen.insert(key).inserted else { continue }
                if accessDecision(rl ?? d) == false { window.accessBlocked = true }
                let label = shortCodexLimitLabel(name)
                window.labelOverride = slot == "secondary_window" ? "\(label) \(window.kind.shortLabel)" : label
                out.append(window)
            }
        }
        return out
    }

    /// Compact ring/hover label: "GPT-5.3-Codex-Spark" → "Spark".
    static func shortCodexLimitLabel(_ name: String) -> String {
        if let last = name.split(separator: "-").last, last.count >= 3 {
            return String(last)
        }
        if name.count <= 12 { return name }
        return String(name.suffix(12))
    }

    /// Codex returns `used_percent` in [0, 100] (sometimes fractional).
    /// Prefer absolute token/credit counters when the payload includes them.
    /// `reset_at` is unix seconds; `reset_after_seconds` is a relative fallback.
    /// `limit_window_seconds` → kind (5h / wk / mo).
    /// Returns `nil` when the window object is absent (JSON null / missing).
    static func parseWindow(_ obj: Any?, fetchedAt: Date = Date()) -> WindowUsage? {
        guard let d = obj as? [String: Any] else { return nil }
        // Codex often sends a countdown from the fetch instant as well.
        let countdown = JSONNumber.double(d["reset_after_seconds"])
            .flatMap { $0 >= 0 ? fetchedAt.addingTimeInterval($0) : nil }
        return WindowUsage(
            json: d,
            percent: JSONNumber.double(d["used_percent"]),
            resetAt: JSONDate.epoch(d["reset_at"]) ?? countdown,
            kind: .fromLimitSeconds(JSONNumber.double(d["limit_window_seconds"]))
        )
    }
}
