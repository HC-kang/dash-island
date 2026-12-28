import Foundation
import os

/// xAI Grok CLI usage via `cli-chat-proxy.grok.com/v1/billing`.
///
/// **Credentials:** per-account folder under Application Support
/// (`accounts/<uuid>/` as `GROK_HOME`). Auth lives at `$GROK_HOME/auth.json`
/// (issuer-keyed map; preferred `https://auth.x.ai…`).
///
/// Managed tokens are **refreshed by this app** via `auth.x.ai/oauth2/token`
/// (same OIDC client id stored in the session). Refresh tokens rotate —
/// write-back is atomic. We never touch the user's default `~/.grok` keychain.
struct GrokAdapter: VendorAdapter {
    let id: VendorID = "grok"
    let displayName = "Grok"
    /// Billing proxy is undocumented for rate limits — stay conservative.
    let minPollSeconds = 300

    private static let creditsURL = URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!
    private static let defaultBillingURL = URL(string: "https://cli-chat-proxy.grok.com/v1/billing")!
    /// Verified against live Grok CLI sessions (form body, not JSON).
    private static let oauthTokenURL = URL(string: "https://auth.x.ai/oauth2/token")!
    private static let preferredIssuer = "https://auth.x.ai"
    private static let tokenAuthHeader = "xai-grok-cli"
    private static let tokenSkew: TimeInterval = 5 * 60

    static let cli = VendorCLI(
        name: "Grok",
        product: "Grok CLI",
        binary: "grok",
        folders: [
            "~/.grok/bin", "~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "~/.npm-global/bin",
            "~/.bun/bin", "~/.volta/bin", "~/.local/share/mise/shims", "~/.asdf/shims",
        ],
        homeVariable: "GROK_HOME",
        // `--oauth` selects auth.x.ai OAuth (same session shape Orca reads).
        loginArguments: ["login", "--oauth"],
        blockedKeys: [],
        noSessionCopy: "Grok login finished but no auth.json session was found. Run:"
    )

    // MARK: VendorAdapter

    func beginAdd() async throws -> AddAccountResult {
        try await addAccount { dir, short in
            let session = try await runLogin(grokHome: dir)
            return Self.suggestedLabel(email: session.email, short: short)
        }
    }

    func reauthenticate(_ ref: CredentialRef) async throws -> CredentialRef {
        let dir = try CredentialStore.createDirectory(for: ref)
        let priorToken = Self.readSession(grokHome: dir)?.accessToken
        try await replaceSession(files: Self.authFiles(grokHome: dir)) {
            try await runLogin(grokHome: dir, priorToken: priorToken)
        }
        return ref
    }

    func fetchUsage(_ ref: CredentialRef) async -> UsageSnapshot {
        await Self.fetchUsage(grokHome: CredentialStore.directoryURL(for: ref))
    }

    /// One poll of a managed folder. Tests call it with a temp folder.
    static func fetchUsage(grokHome dir: URL) async -> UsageSnapshot {
        let now = Date()
        let ref = dir.lastPathComponent
        guard var session = Self.readSession(grokHome: dir) else {
            return Self.errorSnapshot(.authRequired, fetchedAt: now)
        }

        // Proactive refresh when access is near/past expiry (managed folder only).
        // A busy token host is soft: the current access may still work, so probe.
        var quiet: UsageSnapshot?
        if !Self.isAccessTokenFresh(session) {
            switch await Self.refreshManagedSession(grokHome: dir, knownRefreshToken: session.refreshToken) {
            case .success(let next):
                session = next
                Log.auth.info("refresh vendor=grok outcome=ok trigger=proactive ref=\(ref.short)")
            case .rejected:
                return Self.errorSnapshot(.authRequired, fetchedAt: now)
            case .unavailable(let message, let retryAt):
                quiet = TokenHostFailure.quietSnapshot(message: message, retryAt: retryAt, fetchedAt: now)
            case .skipped:
                break
            }
        }

        var snap = await Self.probeUsage(session: session, fetchedAt: now)

        // Reactive: billing 401/403 → one forced refresh + retry.
        if case .authRequired = snap.error {
            if let quiet { return quiet }
            switch await Self.refreshManagedSession(grokHome: dir, knownRefreshToken: session.refreshToken) {
            case .success(let next):
                snap = await Self.probeUsage(session: next, fetchedAt: Date())
                if snap.error == nil {
                    Log.auth.info("refresh vendor=grok outcome=ok trigger=reactive ref=\(ref.short)")
                }
            case .rejected, .skipped:
                snap = Self.errorSnapshot(.authRequired, fetchedAt: Date())
            case .unavailable(let message, let retryAt):
                snap = TokenHostFailure.quietSnapshot(message: message, retryAt: retryAt, fetchedAt: Date())
            }
        }
        return snap
    }

    // MARK: - Login
    //
    // Add never copies the user's global `~/.grok/auth.json` any more: that
    // clone shared one refresh-token family, so our rotation logged the user's
    // own `grok` out (and theirs broke ours). No CLI found → install it.

    /// `$GROK_HOME/auth.json`, plus the nested copy a HOME-isolated login writes.
    static func authFiles(grokHome: URL) -> [URL] {
        CredentialStore.authFiles(in: grokHome, nested: ".grok")
    }

    static func clearManagedCredentials(grokHome: URL) {
        CredentialStore.removeSession(authFiles(grokHome: grokHome), in: grokHome, vendor: "grok")
    }

    /// `priorToken` is never accepted as the new login's result.
    @discardableResult
    private func runLogin(grokHome: URL, priorToken: String? = nil) async throws -> GrokSession {
        try await Self.cli.signIn(home: grokHome) { _ in
            guard let session = Self.readSession(grokHome: grokHome) else { return false }
            return Self.isAcceptableLogin(session, priorAccessToken: priorToken)
        }
        return try Self.cli.require(Self.readSession(grokHome: grokHome), home: grokHome)
    }

    private static func suggestedLabel(email: String?, short: String) -> String {
        if let email, !email.isEmpty {
            // Keep label short: local-part only when it looks like an email.
            let local = email.split(separator: "@").first.map(String.init) ?? email
            return "Grok \(local)"
        }
        return "Grok \(short)"
    }

    // MARK: - Credential read

    struct GrokSession: Equatable {
        var accessToken: String
        var userId: String?
        var email: String?
        var teamId: String?
        var expiresAt: Date?
        /// For managed refresh write-back.
        var refreshToken: String? = nil
        var oidcClientID: String? = nil
        var issuerMapKey: String? = nil
        var filePath: URL? = nil
    }

    typealias RefreshOutcome = TokenRefreshOutcome<GrokSession>

    /// Prefer `$GROK_HOME/auth.json`; fall back to nested `.grok/auth.json`
    /// if login was done with HOME=managed instead of GROK_HOME.
    static func readSession(grokHome: URL) -> GrokSession? {
        firstSession(in: authFiles(grokHome: grokHome), parse: parseAuthJSON, file: \.filePath)
    }

    /// Decode Grok issuer-keyed `auth.json`. Prefers `https://auth.x.ai…` entries.
    static func parseAuthJSON(_ data: Data) -> GrokSession? {
        guard let blob = data.jsonObject else { return nil }
        var preferredKeySeen = false
        var expiredPreferred: GrokSession?
        var fallback: GrokSession?

        for (key, value) in blob {
            let isPreferred = isPreferredIssuerKey(key)
            if isPreferred { preferredKeySeen = true }
            guard let entry = value as? [String: Any],
                  let token = entry["key"] as? String,
                  !token.isEmpty
            else { continue }

            let clientID = (entry["oidc_client_id"] as? String)
                ?? issuerClientID(fromMapKey: key)
            let session = GrokSession(
                accessToken: token,
                userId: entry["user_id"] as? String,
                email: entry["email"] as? String,
                teamId: entry["team_id"] as? String,
                expiresAt: isoDate(entry["expires_at"]),
                refreshToken: {
                    let r = entry["refresh_token"] as? String
                    return (r?.isEmpty == false) ? r : nil
                }(),
                oidcClientID: clientID,
                issuerMapKey: key
            )
            if isPreferred {
                if isAccessTokenFresh(session) {
                    return session
                }
                if expiredPreferred == nil {
                    expiredPreferred = session
                }
                continue
            }
            if fallback == nil {
                fallback = session
            }
        }

        // Alternate issuers only when no preferred key exists (matches Orca).
        // Prefer expired preferred over nil so refresh can recover.
        if let expiredPreferred {
            return expiredPreferred
        }
        if preferredKeySeen {
            return nil
        }
        return fallback
    }

    /// `https://auth.x.ai::b1a00492-…` → client id suffix.
    static func issuerClientID(fromMapKey key: String) -> String? {
        let parts = key.split(separator: "::", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        return parts[1]
    }

    /// Refresh managed auth.json via OIDC token endpoint. Rotates refresh_token.
    /// `knownRefreshToken` is the one the caller read: a different one in the
    /// file means `grok` (account-cli) rotated it, so adopt and skip the POST.
    static func refreshManagedSession(grokHome: URL, knownRefreshToken: String? = nil) async -> RefreshOutcome {
        guard let lock = await CredentialStore.acquireRefreshLock(in: grokHome) else {
            return .unavailable("token quiet — refresh busy", retryAt: nil)
        }
        defer { lock.release() }
        guard var session = readSession(grokHome: grokHome),
              let refresh = session.refreshToken, !refresh.isEmpty,
              let clientID = session.oidcClientID, !clientID.isEmpty,
              let mapKey = session.issuerMapKey,
              let path = session.filePath,
              var root = (try? Data(contentsOf: path))?.jsonObject,
              var entry = root[mapKey] as? [String: Any]
        else {
            return .skipped
        }
        if let knownRefreshToken, refresh != knownRefreshToken {
            Log.auth.info("refresh vendor=grok outcome=adopted ref=\(grokHome.lastPathComponent.short)")
            return .success(session)
        }

        var request = TokenHost.request(oauthTokenURL, body: TokenHost.form([
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": clientID,
        ]))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return await TokenHost.refresh(request, vendor: "grok", file: path) { answer in
            guard let resp = answer.jsonObject,
                  let access = resp["access_token"] as? String,
                  !access.isEmpty
            else { return nil }

            session.accessToken = access
            entry["key"] = access
            if let newRefresh = resp["refresh_token"] as? String, !newRefresh.isEmpty {
                session.refreshToken = newRefresh
                entry["refresh_token"] = newRefresh
            }
            let expiry = Date().addingTimeInterval(JSONNumber.double(resp["expires_in"]) ?? 21_600)
            session.expiresAt = expiry
            entry["expires_at"] = JSONDate().string(expiry)
            root[mapKey] = entry
            guard let updated = try? JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys]
            ) else { return nil }
            return (updated, session)
        }
    }

    static func isPreferredIssuerKey(_ key: String) -> Bool {
        key == preferredIssuer || key.hasPrefix("\(preferredIssuer)::")
    }

    static func isAccessTokenFresh(_ session: GrokSession) -> Bool {
        guard let expiresAt = session.expiresAt else {
            // No expiry on disk — billing 401 will surface a bad token.
            return true
        }
        return expiresAt.timeIntervalSinceNow > tokenSkew
    }

    // MARK: - Usage HTTP

    /// How often to hit the monthly billing URL when weekly credits already work.
    /// Weekly alone drives rings + burn; monthly is a secondary ring only.
    nonisolated static let monthlyFetchMinInterval: TimeInterval = 15 * 60

    private struct MonthlyEntry: Sendable {
        let at: Date
        let window: WindowUsage?
        let failed: Bool
    }

    /// Thrift cache, one entry per account. Two accounts fetch in parallel,
    /// and an unlocked Dictionary written from both is undefined behavior.
    private static let monthlyCache = OSAllocatedUnfairLock(initialState: [String: MonthlyEntry]())

    /// The account: user id, else its managed file. Never a token prefix —
    /// JWTs share their first characters, so accounts would swap months.
    static func monthlyCacheKey(_ session: GrokSession) -> String {
        session.userId ?? session.filePath?.path ?? session.accessToken
    }

    static func probeUsage(session: GrokSession, fetchedAt: Date) async -> UsageSnapshot {
        switch await fetchBilling(url: creditsURL, session: session) {
        case .failure(let error):
            return errorSnapshot(error, fetchedAt: fetchedAt)
        case .success(let data):
            guard let config = data.jsonObject.flatMap(resolveBillingConfig) else {
                return errorSnapshot(
                    .unavailable("Grok billing response did not include config"),
                    fetchedAt: fetchedAt
                )
            }
            let plan = config["subscriptionTier"] as? String
            let cacheKey = monthlyCacheKey(session)

            if let weekly = mapWeeklyCredits(config) {
                // Live Grok credits are **weekly**, not 5h. Monthly is optional
                // secondary — throttle to cut dual HTTP load (was every poll).
                let monthly = await fetchMonthlyThrottled(session: session, cacheKey: cacheKey, now: fetchedAt)
                return UsageSnapshot(
                    primary: weekly,
                    secondary: monthly.window,
                    plan: plan,
                    fetchedAt: fetchedAt,
                    error: nil,
                    monthlyLookupFailed: monthly.failed
                )
            }

            // No weekly % — monthly-only accounts (always fetch monthly).
            switch await fetchBilling(url: defaultBillingURL, session: session) {
            case .failure(let error):
                return errorSnapshot(error, fetchedAt: fetchedAt)
            case .success(let monthlyData):
                let root = monthlyData.jsonObject ?? [:]
                if let monthly = mapMonthlyUsage(resolveBillingConfig(root) ?? root) {
                    storeMonthlyCache(key: cacheKey, window: monthly, at: fetchedAt)
                }
                return parseMonthlyFallback(
                    creditsData: data,
                    monthlyData: monthlyData,
                    fetchedAt: fetchedAt
                )
            }
        }
    }

    /// Monthly billing at most every `monthlyFetchMinInterval` per session key.
    private static func fetchMonthlyThrottled(
        session: GrokSession,
        cacheKey: String,
        now: Date
    ) async -> (window: WindowUsage?, failed: Bool) {
        let cached = monthlyCache.withLock { $0[cacheKey] }
        var prior = cached?.window
        prior?.cached = true
        if let cached, now.timeIntervalSince(cached.at) < monthlyFetchMinInterval {
            return (prior, cached.failed)
        }
        let response = await fetchBilling(url: defaultBillingURL, session: session)
        if case .success(let data) = response, let config = data.jsonObject.flatMap(resolveBillingConfig) {
            let window = mapMonthlyUsage(config)
            // A valid weekly-only plan need not have a monthly limit. A
            // malformed limit or failed request cannot establish that absence.
            if window != nil || config["monthlyLimit"] == nil || moneyVal(config["monthlyLimit"]) == 0 {
                storeMonthlyCache(key: cacheKey, window: window, at: now)
                return (window, false)
            }
        }
        storeMonthlyCache(key: cacheKey, window: prior, at: now, failed: true)
        return (prior, true)
    }

    private static func storeMonthlyCache(key: String, window: WindowUsage?, at: Date, failed: Bool = false) {
        monthlyCache.withLock { $0[key] = MonthlyEntry(at: at, window: window, failed: failed) }
    }

    private static func fetchBilling(url: URL, session: GrokSession) async -> Result<Data, UsageError> {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue(tokenAuthHeader, forHTTPHeaderField: "X-XAI-Token-Auth")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let userId = session.userId, !userId.isEmpty {
            req.setValue(userId, forHTTPHeaderField: "x-userid")
        }
        return await usageBody(req)
    }

    /// Parse credits billing JSON → snapshot. Exposed for unit tests.
    static func parseCreditsResponse(data: Data, fetchedAt: Date = Date()) -> UsageSnapshot {
        guard let root = data.jsonObject else {
            return errorSnapshot(.parse("parse error"), fetchedAt: fetchedAt)
        }
        guard let config = resolveBillingConfig(root) else {
            return errorSnapshot(
                .unavailable("Grok billing response did not include config"),
                fetchedAt: fetchedAt
            )
        }
        let plan = config["subscriptionTier"] as? String
        if let weekly = mapWeeklyCredits(config) {
            return UsageSnapshot(
                primary: weekly,
                secondary: nil,
                plan: plan,
                fetchedAt: fetchedAt,
                error: nil
            )
        }
        // No weekly — caller may try monthly fallback. "Not reported", never a real 0%.
        var empty = WindowUsage(usedFraction: 0, kind: .unknown)
        empty.reported = false
        return UsageSnapshot(
            primary: empty,
            secondary: nil,
            plan: plan,
            fetchedAt: fetchedAt,
            error: nil
        )
    }

    /// Parse monthly-only path after credits view lacked weekly %. Exposed for tests.
    static func parseMonthlyFallback(
        creditsData: Data,
        monthlyData: Data,
        fetchedAt: Date = Date()
    ) -> UsageSnapshot {
        let monthlyRoot = monthlyData.jsonObject ?? [:]
        let creditsConfig = creditsData.jsonObject.flatMap(resolveBillingConfig) ?? [:]
        let monthlyConfig = resolveBillingConfig(monthlyRoot) ?? monthlyRoot
        let plan = (creditsConfig["subscriptionTier"] as? String)
            ?? (monthlyConfig["subscriptionTier"] as? String)

        if let monthly = mapMonthlyUsage(monthlyConfig) {
            return UsageSnapshot(
                primary: monthly, // already .monthly kind
                secondary: nil,
                plan: plan,
                fetchedAt: fetchedAt,
                error: nil
            )
        }
        return errorSnapshot(
            .unavailable("Grok billing response did not include credit usage"),
            fetchedAt: fetchedAt
        )
    }

    static func resolveBillingConfig(_ root: [String: Any]) -> [String: Any]? {
        if let config = root["config"] as? [String: Any] {
            return config
        }
        if root["creditUsagePercent"] != nil
            || root["monthlyLimit"] != nil
            || root["subscriptionTier"] != nil
        {
            return root
        }
        return nil
    }

    /// Weekly credits: `creditUsagePercent` always ÷100. Confirmed-weekly with
    /// omitted percent → 0 (protobuf zero). Kind is always `.weekly` (not 5h).
    static func mapWeeklyCredits(_ config: [String: Any]) -> WindowUsage? {
        let percent = numberValue(config["creditUsagePercent"])
        if let percent {
            let fraction = min(1, max(0, percent / 100.0))
            return WindowUsage(
                usedFraction: fraction,
                resetAt: periodEndDate(config),
                usedTokens: nil,
                limitTokens: nil,
                kind: .weekly
            )
        }
        if hasConfirmedWeeklyPeriod(config) {
            return WindowUsage(
                usedFraction: 0,
                resetAt: periodEndDate(config),
                usedTokens: nil,
                limitTokens: nil,
                kind: .weekly
            )
        }
        return nil
    }

    /// Monthly: `used.val / monthlyLimit.val` when limit > 0.
    /// Absolute counters are kept for burn (much finer than weekly whole-percent).
    static func mapMonthlyUsage(_ config: [String: Any]) -> WindowUsage? {
        guard let limit = moneyVal(config["monthlyLimit"]), limit > 0,
              let used = moneyVal(config["used"])
        else { return nil }
        let fraction = min(1, max(0, used / limit))
        return WindowUsage(
            usedFraction: fraction,
            resetAt: periodEndDate(config),
            usedTokens: JSONNumber.int64(used),
            limitTokens: JSONNumber.int64(limit),
            kind: .monthly
        )
    }

    static func hasConfirmedWeeklyPeriod(_ config: [String: Any]) -> Bool {
        guard let period = config["currentPeriod"] as? [String: Any],
              let type = period["type"] as? String,
              type == "USAGE_PERIOD_TYPE_WEEKLY"
        else { return false }
        return timestampsMatch(period["start"], config["billingPeriodStart"])
            && timestampsMatch(period["end"], config["billingPeriodEnd"])
    }

    private static func periodEndDate(_ config: [String: Any]) -> Date? {
        if let period = config["currentPeriod"] as? [String: Any],
           let end = isoDate(period["end"])
        {
            return end
        }
        return isoDate(config["billingPeriodEnd"])
    }

    static func moneyVal(_ value: Any?) -> Double? {
        guard let obj = value as? [String: Any] else { return nil }
        return numberValue(obj["val"])
    }

    static func numberValue(_ value: Any?) -> Double? {
        JSONNumber.double(value)
    }

    static func timestampsMatch(_ left: Any?, _ right: Any?) -> Bool {
        guard let l = isoDate(left), let r = isoDate(right) else { return false }
        return abs(l.timeIntervalSince1970 - r.timeIntervalSince1970) < 0.001
    }

    private static func isoDate(_ value: Any?) -> Date? {
        (value as? String).flatMap(JSONDate().iso)
    }
}
