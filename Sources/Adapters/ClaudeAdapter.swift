import Foundation
import Security

/// Anthropic Claude Code usage via `/api/oauth/usage`.
///
/// **Credentials (multi-account safe):** each account owns
/// `accounts/<uuid>/.credentials.json`. Poll and refresh never read Keychain via
/// `SecItem` (no password sheet); only the gated CLI-ping fallback harvests
/// through `/usr/bin/security`.
/// Claude CLI on macOS writes login to `Claude Code-credentials-<sha8(configDir)>`
/// — a **new item per account folder**. We copy that once after Add, then
/// delete it so Keychain is not a graveyard of hashes. Reauth prefers HTTP
/// refresh of the file (refresh_token lives ~27d) over another CLI login.
///
/// Two credential kinds on disk:
/// 1. **Long-lived setup-token** (older builds let users paste one) — no
///    refresh; often lacks `user:profile` for usage.
/// 2. **CLI OAuth** (`claude auth login`) — short access + refresh_token. We
///    own refresh via the public Claude Code client id, with a **process-wide**
///    gate so multi-account polls do not 429-storm `oauth/token`.
struct ClaudeAdapter: VendorAdapter {
    let id: VendorID = "claude"
    let displayName = "Claude"
    /// Usage floor for the `oauth/usage` **GET only**.
    ///
    /// This was 1_800 to protect `oauth/token` from multi-account 429 storms, but
    /// a poll almost never touches that endpoint: the access token lives ~8h and
    /// `fetchUsage` only refreshes when `shouldProactiveRefresh` says so. Refresh
    /// spacing already has its own gates (`ClaudeRefreshNextAllowedAtByAccount`
    /// plus the shared `globalRefresh429Quiet`). Tying the GET to them left rings
    /// ~37m stale, so the two concerns are separated here.
    let minPollSeconds = 60

    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private static let oauthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    /// Access-token skew (Orca uses 5m). Refresh *before* usage 401 so the
    /// ~27-day refresh_token is rotated instead of dying unused.
    private static let expiryBuffer: TimeInterval = 5 * 60
    /// Rotate while the refresh token still has this much life (reference client:
    /// last-minute refresh 400-kills the family at ~27–30 days).
    private static let refreshRotateBuffer: TimeInterval = 24 * 60 * 60
    /// Fallback when `refreshTokenExpiresAt` is missing: don't POST a blob
    /// whose access expired more than a week ago.
    private static let maxStaleForRefresh: TimeInterval = 7 * 24 * 3600
    /// Minimum gap between *any* Claude OAuth refresh calls app-wide.
    private static let globalRefreshMinGap: TimeInterval = 15 * 60
    /// Quiet after *both* token hosts 429. Was 3h — that left 20h-stale rings
    /// with “retry in 4h”. 15m is enough to stop a stampede.
    private static let globalRefresh429Quiet: TimeInterval = 15 * 60
    private static let credentialsFileName = ".credentials.json"
    static let cliUserAgent = "claude-code/2.1.121"
    static let betaHeader = "oauth-2025-04-20"
    private static let keychainServiceBase = "Claude Code-credentials"
    /// Token hosts (Claude Code has moved between these; try both).
    /// console first: the reference client's working issuer; platform often 429s first.
    private static let oauthTokenURLs: [URL] = [
        URL(string: "https://console.anthropic.com/v1/oauth/token")!,
        URL(string: "https://platform.claude.com/v1/oauth/token")!,
    ]

    static let cli = VendorCLI(
        name: "Claude",
        product: "Claude Code CLI",
        binary: "claude",
        folders: ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.bun/bin", "~/.npm-global/bin"],
        homeVariable: "CLAUDE_CONFIG_DIR",
        // `--claudeai` selects subscription OAuth (required for /api/oauth/usage).
        loginArguments: ["auth", "login", "--claudeai"],
        // Either one would short-circuit the OAuth login of the managed folder.
        blockedKeys: ["CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY"],
        noSessionCopy: """
        Claude login finished but no credentials file appeared. Complete browser \
        sign-in, then retry. Dash copies tokens into this account folder and \
        deletes the CLI’s per-folder Keychain item so it is not left behind.
        """
    )

    /// Serializes OAuth refresh so two Claude accounts cannot 429 the token host.
    /// `var` only so tests can swap in a gate on throwaway defaults.
    nonisolated(unsafe) static var refreshGate = ClaudeRefreshGate()
    /// Starts the detached CLI ping after a failed token host. Tests replace
    /// it: a real ping spawns `claude` and reads the Keychain.
    nonisolated(unsafe) static var backgroundPing: (URL, String?) -> Date? = {
        startBackgroundCLIPing(configDir: $0, failedAccessToken: $1)
    }

    // MARK: VendorAdapter

    func beginAdd() async throws -> AddAccountResult {
        try await addAccount(discard: Self.clearManagedCredentials) { dir, short in
            try await runLogin(configDir: dir)
            // H2: browser add used to markAuthenticated on harvest alone.
            try await Self.verifyUsageAccess(configDir: dir)
            let creds = try Self.requireCredentials(configDir: dir)
            return Self.suggestedLabel(plan: creds.subscriptionType, short: short)
        }
    }

    func reauthenticate(_ ref: CredentialRef) async throws -> CredentialRef {
        let dir = try CredentialStore.createDirectory(for: ref)
        let credPath = dir.appendingPathComponent(Self.credentialsFileName, isDirectory: false)
        var priorFile = try? Data(contentsOf: credPath)

        func restorePriorFile() {
            if let priorFile {
                try? CredentialStore.writeSecret(priorFile, to: credPath)
            } else {
                Self.clearManagedCredentials(configDir: dir)
            }
        }

        do {
            // Prefer HTTP refresh of the managed file. Browser login is what
            // creates a new `Claude Code-credentials-<sha8>` item and the
            // Keychain password sheet — skip it when the refresh_token still works.
            if let creds = Self.readCredentials(configDir: dir),
               Self.canAttemptRefresh(creds)
            {
                let outcome = await Self.refreshManagedCredentialsDetailed(
                    configDir: dir,
                    failedAccessToken: creds.accessToken,
                    force: true
                )
                switch Self.reauthStep(for: outcome) {
                case .finished:
                    // Fresh access. Usage 429 is keep; 401 falls through to browser.
                    if let live = Self.readCredentials(configDir: dir) {
                        let snap = await Self.probeUsage(
                            token: live.accessToken,
                            plan: live.subscriptionType,
                            fetchedAt: Date()
                        )
                        switch Self.usageSmokeDecision(snap) {
                        case .pass, .softKeep:
                            Self.discardCLIKeychainCopy(configDir: dir)
                            return ref
                        case .reject:
                            break
                        }
                    }
                    // The refresh rotated the token: the pre-refresh file now
                    // holds a spent one. A cancelled browser login restores this.
                    priorFile = try? Data(contentsOf: credPath)
                case .keepExisting:
                    // Token host 429 / blip — session is still ours. Never a
                    // "Reauthenticate failed" sheet; polls will retry.
                    Self.discardCLIKeychainCopy(configDir: dir)
                    return ref
                case .needBrowser:
                    break
                }
            }

            let prior = Self.readCredentials(configDir: dir)
            // Keep the managed file until a new session is accepted so cancel
            // is non-destructive. Wipe only the CLI’s hashed Keychain leftover.
            Self.deleteScopedKeychainItem(configDir: dir)
            await Self.runLogout(configDir: dir)
            try await runLogin(
                configDir: dir,
                priorAccessToken: prior?.accessToken,
                priorRefreshToken: prior?.refreshToken
            )
            try await Self.verifyUsageAccess(configDir: dir)
            _ = try Self.requireCredentials(configDir: dir)
            Self.discardCLIKeychainCopy(configDir: dir)
            return ref
        } catch {
            restorePriorFile()
            throw VendorLoginError.reauth(error)
        }
    }

    /// What Reauthenticate should do after an HTTP refresh attempt.
    /// 429 is not failure — the refresh_token is still live.
    enum ReauthStep: Equatable {
        case finished
        case keepExisting
        case needBrowser
    }

    static func reauthStep(for outcome: RefreshOutcome) -> ReauthStep {
        switch outcome {
        case .success, .adopted:
            return .finished
        case .rateLimited, .deferred, .unavailable:
            return .keepExisting
        case .rejected, .skipped:
            return .needBrowser
        }
    }

    /// Hit `/api/oauth/usage` once so leftover / scope-deficient tokens fail at login time.
    static func verifyUsageAccess(configDir: URL) async throws {
        guard let creds = readCredentials(configDir: configDir) else {
            throw VendorLoginError.reauthFailed("No credentials written.")
        }
        let snap = await probeUsage(
            token: creds.accessToken,
            plan: creds.subscriptionType,
            fetchedAt: Date()
        )
        switch usageSmokeDecision(snap) {
        case .pass:
            return
        case .softKeep:
            if case .rateLimited = snap.error {
                Log.auth.info("smoke-test vendor=claude outcome=rateLimited action=keep")
            } else {
                Log.auth.info("smoke-test vendor=claude outcome=soft error=\(String(describing: snap.error))")
            }
        case .reject:
            throw VendorLoginError.reauthFailed(
                """
                Token rejected by Anthropic (invalid or missing scopes).
                `claude setup-token` usually cannot read usage — it lacks user:profile.
                Use Sign in again → browser sign-in instead:
                  \(cli.loginCommand(home: configDir.path))
                """
            )
        }
    }

    func fetchUsage(_ ref: CredentialRef) async -> UsageSnapshot {
        let now = Date()
        let dir = CredentialStore.directoryURL(for: ref)

        // A background CLI ping may be rewriting this folder right now.
        if let pending = Self.pingPendingSnapshot(configDir: dir, now: now) { return pending }

        // File is SoT. Drop the CLI’s hashed Keychain copy if we already
        // persisted — otherwise each account UUID leaves a new item behind.
        Self.discardCLIKeychainCopy(configDir: dir)

        guard var creds = Self.readCredentials(configDir: dir) else {
            return Self.errorSnapshot(.authRequired, fetchedAt: now)
        }

        // Long-lived / pasted token: no refresh. Anthropic's setup-token is
        // model-only — `/api/oauth/usage` requires user:profile from full login.
        if Self.isLongLived(creds) {
            let snap = await Self.probeUsage(
                token: creds.accessToken,
                plan: creds.subscriptionType,
                fetchedAt: now
            )
            if case .authRequired = snap.error {
                Log.auth.warn("token vendor=claude outcome=missingUsageScopes ref=\(ref.short)")
                return Self.errorSnapshot(
                    .unavailable(
                        "setup-token can’t read usage (no user:profile). Sign in again → browser sign-in"
                    ),
                    fetchedAt: now
                )
            }
            return Self.logUsage(snap, ref: ref)
        }

        // --- Short-lived CLI OAuth (managed file only) ---
        // Orca: refresh 5m before access expiry. reference client: rotate the
        // refresh_token a day before *it* dies (~27d), not after usage 401.
        if Self.shouldProactiveRefresh(creds, now: now) {
            switch await Self.refreshManagedCredentialsDetailed(configDir: dir) {
            case .success(let next), .adopted(let next):
                creds = next
            case .rejected:
                return Self.errorSnapshot(.authRequired, fetchedAt: now)
            case .rateLimited, .deferred, .skipped, .unavailable:
                break
            }
        }

        var snap = await Self.probeUsage(
            token: creds.accessToken,
            plan: creds.subscriptionType,
            fetchedAt: now
        )
        guard Self.shouldAttemptRefresh(after: snap.error, credentials: creds, now: now) else {
            return Self.logUsage(snap, ref: ref)
        }

        snap = await Self.refreshThenProbe(
            configDir: dir,
            ref: ref,
            failedAccessToken: creds.accessToken,
            fallback: snap
        )
        return Self.logUsage(snap, ref: ref)
    }

    /// Gated recover + re-probe. Soft outcomes keep orchestrator last-good rings.
    /// This managed dir is ours: extend from the file's refresh_token via
    /// oauth/token. When the token host fails, one gated `claude -p` ping
    /// (`pingCLIThenAdopt`: 15m while access is dead, else 6h) runs detached
    /// (`startBackgroundCLIPing`) and harvests via `/usr/bin/security`, never
    /// `SecItem`. This path never waits for it.
    static func refreshThenProbe(
        configDir: URL,
        ref: CredentialRef,
        failedAccessToken: String?,
        fallback: UsageSnapshot
    ) async -> UsageSnapshot {
        // The proactive refresh of this poll met a busy token host and started a
        // ping. A second refresh meets the gate that step closed and asks for a
        // retry 15m out; the ping lands within its budget. Retry at its end.
        if let pending = pingPendingSnapshot(configDir: configDir) {
            Log.auth.info("refresh vendor=claude outcome=pingPending ref=\(ref.short)")
            return pending
        }
        switch await refreshManagedCredentialsDetailed(
            configDir: configDir,
            failedAccessToken: failedAccessToken
        ) {
        case .success(let refreshed), .adopted(let refreshed):
            Log.auth.info("recovery vendor=claude outcome=ok ref=\(ref.short)")
            return await probeUsage(
                token: refreshed.accessToken,
                plan: refreshed.subscriptionType,
                fetchedAt: Date()
            )
        case .rateLimited(let retryAt):
            // Token-host 429 is not a usage-quota 429. Do not feed the
            // orchestrator’s 2h/4h/6h streak — that painted “retry in 4h”
            // on 20h-stale rings.
            return await probeCurrentAccessOrQuiet(
                configDir: configDir, ref: ref,
                message: "token quiet — oauth rate limited", retryAt: retryAt
            )
        case .deferred(let until):
            // Our own spacing, nothing is wrong: no red caption, retry when it opens.
            return await probeCurrentAccessOrQuiet(
                configDir: configDir, ref: ref,
                message: "refresh pending", retryAt: until
            )
        case .rejected:
            Log.auth.warn("refresh vendor=claude outcome=rejected ref=\(ref.short)")
            return errorSnapshot(.authRequired, fetchedAt: Date())
        case .unavailable(let message):
            Log.auth.warn("refresh vendor=claude outcome=unavailable ref=\(ref.short) reason=\(message)")
            if fallback.error != nil {
                return errorSnapshot(
                    .unavailable("token quiet — \(message)"),
                    fetchedAt: Date()
                )
            }
            return fallback
        case .skipped:
            // No refresh token (or unreadable file): nothing left to recover with
            // internally. Only this case earns the reconnect warning.
            if fallback.error != nil {
                Log.auth.warn("refresh vendor=claude outcome=impossible ref=\(ref.short)")
                return errorSnapshot(.authRequired, fetchedAt: Date())
            }
            return fallback
        }
    }

    /// The current access token may still work; otherwise a soft, ring-keeping
    /// error whose `retryAt` tells the orchestrator exactly when to try again.
    private static func probeCurrentAccessOrQuiet(
        configDir: URL,
        ref: CredentialRef,
        message: String,
        retryAt: Date?
    ) async -> UsageSnapshot {
        if let file = readCredentials(configDir: configDir) {
            let live = await probeUsage(
                token: file.accessToken,
                plan: file.subscriptionType,
                fetchedAt: Date()
            )
            if live.error == nil { return live }
            if case .rateLimited = live.error { return live }
        }
        Log.auth.info("refresh vendor=claude outcome=quiet ref=\(ref.short) reason=\(message)")
        return TokenHostFailure.quietSnapshot(message: message, retryAt: retryAt, fetchedAt: Date())
    }

    /// Background CLI refresh pings, keyed by managed folder.
    static let cliPings = CLIPingRegistry()
    /// Ping spawn (45s) + `security` harvest (4s) + slack.
    static let cliPingBudget: TimeInterval = 60

    /// While a CLI ping runs, the CLI may delete `.credentials.json` and write
    /// Keychain. A poll in that gap would read "no credentials" (red reauth) or
    /// drop the Keychain copy before the harvest. Wait for the ping instead.
    static func pingPendingSnapshot(configDir: URL, now: Date = Date()) -> UsageSnapshot? {
        guard let until = cliPings.runningUntil(configDir.path, now: now) else { return nil }
        return TokenHostFailure.quietSnapshot(message: "refresh pending", retryAt: until, fetchedAt: now)
    }

    /// Run `pingCLIThenAdopt` detached: it can take ~50s and must not hold a
    /// poll. Its harvest lands in the managed file; the next poll adopts it.
    /// Returns when that poll should look again, or nil when no ping runs
    /// (spawned too recently).
    static func startBackgroundCLIPing(configDir: URL, failedAccessToken: String?, now: Date = Date()) -> Date? {
        let key = configDir.path
        if let running = cliPings.runningUntil(key, now: now) { return running }
        guard !pingRecentlyAttempted(configDir: configDir, now: now, gap: cliPingGap(configDir: configDir)) else {
            return nil
        }
        let slot = cliPings.reserve(key, until: now.addingTimeInterval(cliPingBudget), now: now)
        guard slot.started else { return slot.end }
        Log.auth.info("cliPing vendor=claude outcome=started ref=\(configDir.lastPathComponent.short) mode=background")
        let task = Task.detached(priority: .utility) {
            _ = await pingCLIThenAdopt(configDir: configDir, failedAccessToken: failedAccessToken)
            cliPings.finish(key)
        }
        cliPings.attach(key, task: task)
        return slot.end
    }

    /// Access ~8h; CLI login is not. Dead access retries every 15m, not 6h.
    static func cliPingGap(configDir: URL) -> TimeInterval {
        let expired = readCredentials(configDir: configDir)
            .map { isExpired($0) } ?? true
        return expired ? 15 * 60 : 6 * 3600
    }

    /// Fallback after both token hosts fail: the CLI still refreshes when
    /// HTTP oauth/token 429s for days (2026-09-02).
    static func pingCLIThenAdopt(
        configDir: URL,
        failedAccessToken: String?
    ) async -> ClaudeCreds? {
        let gap = cliPingGap(configDir: configDir)
        if pingRecentlyAttempted(configDir: configDir, gap: gap) { return nil }
        markPingAttempted(configDir: configDir)
        let before = readCredentials(configDir: configDir)?.accessToken
        guard await spawnManagedRefreshPing(configDir: configDir) else { return nil }
        // Cancelled (account removed): write nothing into a folder being deleted.
        guard !Task.isCancelled else { return nil }
        // Darwin CLI writes Keychain and often *deletes* `.credentials.json`.
        // Harvest via `/usr/bin/security` (no Dash password sheet), then file.
        if let harvested = await harvestScopedCredentialsViaSecurity(configDir: configDir), !Task.isCancelled {
            commitHarvestedCredentials(creds: harvested, configDir: configDir)
            if harvested.accessToken != failedAccessToken,
               harvested.accessToken != before
            {
                return harvested
            }
            if !isExpired(harvested) { return harvested }
        }
        if let file = readCredentials(configDir: configDir) {
            if file.accessToken != failedAccessToken, file.accessToken != before {
                return file
            }
            if !isExpired(file) { return file }
        }
        return nil
    }

    /// `security find-generic-password -w` — the CLI’s ACL allows this without
    /// a Dash Island Keychain prompt. Never `SecItem` with Allow here.
    static func harvestScopedCredentialsViaSecurity(configDir: URL) async -> ClaudeCreds? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = [
            "find-generic-password",
            "-s", scopedKeychainService(for: configDir),
            "-a", NSUserName(),
            "-w",
        ]
        let stdout = Pipe()
        task.standardOutput = stdout
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return nil
        }
        guard await LoginProcess.waitForExit(task, timeout: 4) else { return nil }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        return parseSecurityPasswordStdout(data)
    }

    static func parseSecurityPasswordStdout(_ data: Data) -> ClaudeCreds? {
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let json = trimmed.data(using: .utf8) else { return nil }
        return parseCredentialsJSON(json)
    }

    private static func pingDefaultsKey(configDir: URL) -> String {
        "DashIsland.ClaudeCLIPing.\(configDir.path)"
    }

    static func pingRecentlyAttempted(
        configDir: URL,
        now: Date = Date(),
        gap: TimeInterval = 6 * 3600
    ) -> Bool {
        let t = UserDefaults.standard.double(forKey: pingDefaultsKey(configDir: configDir))
        guard t > 0 else { return false }
        return now.timeIntervalSince(Date(timeIntervalSince1970: t)) < gap
    }

    static func markPingAttempted(configDir: URL, now: Date = Date()) {
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: pingDefaultsKey(configDir: configDir))
    }

    /// Hidden `claude -p ok --model haiku` with this account's CLAUDE_CONFIG_DIR.
    /// No Terminal window — the CLI refreshes and writes the scoped store.
    static func spawnManagedRefreshPing(configDir: URL) async -> Bool {
        guard let path = cli.locate() else { return false }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["-p", "ok", "--model", "haiku", "--max-turns", "1"]
        task.currentDirectoryPath = NSHomeDirectory()
        var env = cli.environment(home: configDir)
        env.removeValue(forKey: "ANTHROPIC_AUTH_TOKEN")
        // Keep automatic authentication maintenance out of work-session usage.
        env["OTEL_RESOURCE_ATTRIBUTES"] = [env["OTEL_RESOURCE_ATTRIBUTES"], "dash_island.purpose=auth_refresh"]
            .compactMap { $0 }.joined(separator: ",")
        task.environment = env
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            Log.auth.warn("cliPing vendor=claude outcome=failed error=\(error.localizedDescription)")
            return false
        }
        await LoginProcess.waitForExit(task, timeout: 45)
        // Folder name only: the full path holds the home directory.
        Log.auth.info("cliPing vendor=claude outcome=finished ref=\(configDir.lastPathComponent.short)")
        return true
    }

    /// Success detail only; the orchestrator logs every failure once, at warn.
    private static func logUsage(_ snap: UsageSnapshot, ref: CredentialRef) -> UsageSnapshot {
        if snap.error == nil {
            let common = snap.ownWindows.filter(\.isReported).map {
                $0.kind.shortLabel + "=" + String(IslandGlance.percent($0.usedFraction)) + "%"
            }.joined(separator: " ")
            let t = snap.tertiary.map { Int(($0.usedFraction * 100).rounded()) }
            let tLabel = snap.tertiary?.displayLabel ?? "-"
            let extraN = snap.extras.count
            Log.fetch.debug("usage vendor=claude outcome=ok ref=\(ref.short) \(common) tert=\(tLabel) \(t ?? -1)% extras=\(extraN)")
        }
        return snap
    }

    // MARK: - Login (managed CLAUDE_CONFIG_DIR)

    /// Wipe app-owned session so the next `claude auth login` cannot succeed
    /// on leftover state. Deletes the managed file, last-good rings, and this
    /// folder's scoped Keychain item only (never the user's default
    /// `Claude Code-credentials`).
    static func clearManagedCredentials(configDir: URL) {
        let credFile = configDir.appendingPathComponent(credentialsFileName, isDirectory: false)
        try? FileManager.default.removeItem(at: credFile)
        CredentialStore.removeLastGoodUsage(inDirectory: configDir)
        deleteScopedKeychainItem(configDir: configDir)
        Log.auth.info("clearCreds vendor=claude ref=\(configDir.lastPathComponent.short)")
    }

    /// Best-effort CLI logout so the next login cannot reuse the scoped session.
    static func runLogout(configDir: URL) async {
        guard let binary = cli.locate() else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: binary)
        task.arguments = ["auth", "logout"]
        task.environment = cli.environment(home: configDir)
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        task.standardInput = Pipe()
        do {
            try task.run()
        } catch {
            return
        }
        await LoginProcess.waitForExit(task, timeout: 8)
    }

    private func runLogin(
        configDir: URL,
        priorAccessToken: String? = nil,
        priorRefreshToken: String? = nil
    ) async throws {
        let prior = Self.readCredentials(configDir: configDir)
        try await Self.cli.signIn(home: configDir) { isLastLook in
            // Silent Keychain only while waiting — a prompt here would fire
            // every second with a *new* hashed service name per account folder.
            guard let creds = Self.harvestLoginCredentials(
                configDir: configDir,
                priorAccessToken: priorAccessToken ?? prior?.accessToken,
                priorRefreshToken: priorRefreshToken ?? prior?.refreshToken,
                allowKeychainPrompt: isLastLook
            ) else { return false }
            Self.commitHarvestedCredentials(creds: creds, configDir: configDir)
            return true
        }
    }

    /// File only. Do not re-harvest Keychain here — that would persist a leftover
    /// session that `runLogin` already rejected (H10).
    static func requireCredentials(configDir: URL) throws -> ClaudeCreds {
        try cli.require(readCredentials(configDir: configDir), home: configDir)
    }

    private static func suggestedLabel(plan: String?, short: String) -> String {
        if let plan, !plan.isEmpty {
            return "Claude \(plan) \(short)"
        }
        return "Claude \(short)"
    }

    // MARK: - Credential storage (file is source of truth)

    struct ClaudeCreds: Equatable {
        var accessToken: String
        var refreshToken: String?
        var subscriptionType: String?
        /// Access-token expiry when known (Claude stores epoch **milliseconds**).
        var expiresAt: Date?
        /// Refresh-token expiry when known (~27d on current Claude OAuth).
        var refreshExpiresAt: Date?
        /// `claude setup-token` paste — do not call oauth/token.
        var longLived: Bool = false
        /// Raw JSON blob (for writing `.credentials.json` into the managed folder).
        var rawJSON: Data?
    }

    /// Managed file only. Polls never read Keychain; the login wait does (`harvestLoginCredentials`).
    static func readCredentials(configDir: URL) -> ClaudeCreds? {
        let path = configDir.appendingPathComponent(credentialsFileName, isDirectory: false)
        return (try? Data(contentsOf: path)).flatMap(parseCredentialsJSON)
    }

    /// Login wait: accept a *new* session only. An existing managed file is
    /// ignored when it matches `prior*` so reauth can keep the file on disk
    /// (cancel-safe) without treating it as a finished login.
    static func harvestLoginCredentials(
        configDir: URL,
        priorAccessToken: String?,
        priorRefreshToken: String?,
        allowKeychainPrompt: Bool = false
    ) -> ClaudeCreds? {
        func acceptable(_ creds: ClaudeCreds?) -> ClaudeCreds? {
            guard let creds else { return nil }
            guard isAcceptableLogin(
                creds,
                priorAccessToken: priorAccessToken,
                priorRefreshToken: priorRefreshToken
            ) else { return nil }
            return creds
        }
        if let hit = acceptable(readCredentials(configDir: configDir)) {
            return hit
        }
        return acceptable(
            readScopedKeychainCredentials(
                configDir: configDir,
                allowPrompt: allowKeychainPrompt
            )
        )
    }

    /// Persist the managed file, then delete the CLI’s hashed Keychain item
    /// so each account UUID does not leave `Claude Code-credentials-<sha8>`.
    static func commitHarvestedCredentials(creds: ClaudeCreds, configDir: URL) {
        // The Keychain item may be the only copy: drop it only once the file is verified.
        guard persistCredentialsFile(creds: creds, configDir: configDir, overwrite: true) else { return }
        deleteScopedKeychainItem(configDir: configDir)
    }

    /// If we already have a file, drop the CLI leftover. Silent (`Fail`) —
    /// never a password sheet.
    static func discardCLIKeychainCopy(configDir: URL) {
        // A running CLI ping owns the Keychain item until its harvest commits.
        guard cliPings.runningUntil(configDir.path) == nil,
              readCredentials(configDir: configDir) != nil
        else { return }
        deleteScopedKeychainItem(configDir: configDir)
    }

    /// Setup-token / pasted long-lived OAuth: no refresh_token (or explicit flag).
    static func isLongLived(_ creds: ClaudeCreds) -> Bool {
        if creds.longLived { return true }
        // setup-token is typically sk-ant-oat01-… and has no refresh in our store.
        let hasRefresh = creds.refreshToken.map { !$0.isEmpty } ?? false
        if !hasRefresh, looksLikeSetupToken(creds.accessToken) { return true }
        return !hasRefresh && creds.expiresAt == nil && !creds.accessToken.isEmpty
    }

    /// `claude setup-token` prints `sk-ant-oat01-…` (long-lived access).
    static func looksLikeSetupToken(_ token: String) -> Bool {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("sk-ant-oat")
    }

    /// Near expiry / already expired / unknown — refresh is *allowed* if canAttempt.
    static func shouldRefresh(_ creds: ClaudeCreds, now: Date = Date()) -> Bool {
        if isLongLived(creds) { return false }
        guard canAttemptRefresh(creds, now: now) else { return false }
        guard let exp = creds.expiresAt else {
            return true
        }
        return now.addingTimeInterval(expiryBuffer) >= exp
    }

    /// Safe to call oauth/token when we have a refresh_token (gate handles 429).
    /// Prefer `refreshTokenExpiresAt` (~27d). Fallback: access `expiresAt` + 7d.
    static func canAttemptRefresh(_ creds: ClaudeCreds, now: Date = Date()) -> Bool {
        if isLongLived(creds) { return false }
        guard let refresh = creds.refreshToken, !refresh.isEmpty else { return false }
        if let refreshExp = creds.refreshExpiresAt {
            return now < refreshExp
        }
        guard let exp = creds.expiresAt else { return true }
        return now < exp.addingTimeInterval(maxStaleForRefresh)
    }

    /// Orca 5m access skew, plus reference client 24h-before-refresh-expiry.
    static func shouldProactiveRefresh(_ creds: ClaudeCreds, now: Date = Date()) -> Bool {
        guard canAttemptRefresh(creds, now: now) else { return false }
        if shouldRefresh(creds, now: now) { return true }
        guard let refreshExp = creds.refreshExpiresAt else { return false }
        return now.addingTimeInterval(refreshRotateBuffer) >= refreshExp
    }

    /// Refresh only after usage 401/403 — never because local expiresAt says so.
    static func shouldAttemptRefresh(
        after error: UsageError?,
        credentials: ClaudeCreds,
        now: Date = Date()
    ) -> Bool {
        guard case .authRequired = error else { return false }
        return canAttemptRefresh(credentials, now: now)
    }

    /// Managed-file adopt: access token rotated since the failed probe.
    static func shouldAdopt(_ creds: ClaudeCreds, failedAccessToken: String?) -> Bool {
        guard let failedAccessToken, !failedAccessToken.isEmpty else { return false }
        return creds.accessToken != failedAccessToken
    }

    static func isExpired(_ creds: ClaudeCreds, now: Date = Date()) -> Bool {
        if isLongLived(creds) { return false }
        guard let exp = creds.expiresAt else { return true }
        return now >= exp
    }

    /// Outcome of a managed-folder OAuth refresh (distinguishes 429 from real reauth).
    enum RefreshOutcome: Equatable {
        case success(ClaudeCreds)
        /// Managed file already has a newer access token (CLI rotated it).
        case adopted(ClaudeCreds)
        case skipped
        /// Token host returned 429 (shared quiet window).
        case rateLimited(Date?)
        /// Our own per-account spacing; retry at the date, nothing is wrong yet.
        case deferred(Date)
        case rejected
        case unavailable(String)
    }

    /// Refresh this account's managed file only. Rotates refresh_token when the
    /// server returns a new one (single-use — must persist atomically).
    /// Multi-account isolation is path-based.
    static func refreshManagedCredentialsDetailed(
        configDir: URL,
        failedAccessToken: String? = nil,
        force: Bool = false
    ) async -> RefreshOutcome {
        let path = configDir.appendingPathComponent(credentialsFileName, isDirectory: false)

        /// The outcome the file already settles, or the session a POST has to refresh.
        func readFile() -> (settled: RefreshOutcome?, stale: (creds: ClaudeCreds, refreshToken: String, json: Data)?) {
            guard let json = try? Data(contentsOf: path), let creds = parseCredentialsJSON(json) else {
                return (.skipped, nil)
            }
            // File-only adopt-before-refresh: if this managed file already rotated, skip POST.
            if shouldAdopt(creds, failedAccessToken: failedAccessToken) { return (.adopted(creds), nil) }
            guard let refresh = creds.refreshToken else { return (.skipped, nil) }
            if failedAccessToken == nil, !shouldProactiveRefresh(creds) { return (.success(creds), nil) }
            return (nil, (creds, refresh, json))
        }
        if let settled = readFile().settled { return settled }

        // Atomic reserve: check + book the gap so two accounts cannot double-POST.
        // User-initiated Reauthenticate passes `force` to try once anyway.
        let gateKey = configDir.path
        if !force, let waitUntil = await refreshGate.reserveAttempt(key: gateKey, gap: globalRefreshMinGap) {
            return .deferred(waitUntil)
        }

        // Held across read → POST → write: a second app copy refreshing this
        // folder finishes first, and the read below adopts what it wrote.
        guard let lock = await CredentialStore.acquireRefreshLock(in: configDir) else {
            return .deferred(Date().addingTimeInterval(60))
        }
        defer { lock.release() }

        // Fresh read after waiting — another poll may have healed the file.
        let current = readFile()
        guard let (creds, refresh, data) = current.stale else { return current.settled ?? .skipped }

        let fields: KeyValuePairs = [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": oauthClientID,
        ]
        let encodings: [(contentType: String, payload: Data?)] = [
            (TokenHost.formType, TokenHost.form(fields)),
            ("application/json", try? JSONSerialization.data(
                withJSONObject: Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.value) })
            )),
        ]

        var lastStatus = 0
        var saw429 = false
        var retry429: Date?
        for tokenURL in oauthTokenURLs {
            var hostRateLimited = false
            for (contentType, payload) in encodings {
                guard let payload else { continue }
                var req = TokenHost.request(tokenURL, body: payload, contentType: contentType)
                req.setValue(cliUserAgent, forHTTPHeaderField: "User-Agent")

                do {
                    let (respData, response) = try await URLSession.shared.data(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        continue
                    }
                    lastStatus = http.statusCode
                    switch http.statusCode {
                    case 200..<300:
                        guard let updated = applyRefreshedToken(existingJSON: data, responseJSON: respData),
                              let next = parseCredentialsJSON(updated)
                        else {
                            await refreshGate.noteAttempt(key: gateKey, gap: globalRefreshMinGap)
                            return .unavailable("token refresh parse failed")
                        }
                        await refreshGate.noteAttempt(key: gateKey, gap: globalRefreshMinGap)
                        do {
                            try CredentialStore.writeSecret(updated, to: path)
                        } catch {
                            // The server already rotated: the old refresh token is spent.
                            Log.auth.error("refresh vendor=claude outcome=writeFailed error=\(error.localizedDescription)")
                            return .unavailable("credential write failed")
                        }
                        Log.auth.info("refresh vendor=claude outcome=ok host=\(tokenURL.host ?? "") type=\(contentType)")
                        return .success(next)
                    case 429:
                        saw429 = true
                        hostRateLimited = true
                        retry429 = cappedTokenRetryDate(http.retryAfterDate)
                        Log.auth.info("refresh vendor=claude http=429 host=\(tokenURL.host ?? "") action=nextHost")
                    case 400, 401, 403:
                        let errBody = String(data: respData, encoding: .utf8) ?? ""
                        if isFatalOAuthRefreshError(status: http.statusCode, body: errBody) {
                            await refreshGate.noteAttempt(key: gateKey, gap: globalRefreshMinGap)
                            Log.auth.warn("refresh vendor=claude outcome=rejected http=\(http.statusCode) host=\(tokenURL.host ?? "")")
                            return .rejected
                        }
                        Log.auth.info("refresh vendor=claude http=\(http.statusCode) host=\(tokenURL.host ?? "") type=\(contentType) action=nextHost")
                    default:
                        Log.auth.warn("refresh vendor=claude http=\(http.statusCode) host=\(tokenURL.host ?? "") type=\(contentType)")
                    }
                } catch {
                    Log.auth.warn("refresh vendor=claude outcome=failed host=\(tokenURL.host ?? "") error=\(error.localizedDescription)")
                }
                if hostRateLimited { break }
            }
        }
        // HTTP oauth/token 429s for days; the Claude CLI still refreshes. The
        // ping runs in the background; look again once it could have landed.
        let pingEnd = (saw429 || lastStatus > 0)
            ? backgroundPing(configDir, failedAccessToken ?? creds.accessToken)
            : nil
        if saw429 {
            let retry = retry429 ?? Date().addingTimeInterval(globalRefresh429Quiet)
            await refreshGate.noteRateLimited(until: retry)
            return .rateLimited(min(retry, pingEnd ?? retry))
        }
        await refreshGate.noteAttempt(key: gateKey, gap: globalRefreshMinGap)
        if let pingEnd {
            return .deferred(pingEnd)
        }
        if lastStatus > 0 {
            return .unavailable("token refresh HTTP \(lastStatus)")
        }
        return .unavailable("token refresh: network error")
    }

    /// Never honor a token-host Retry-After past `globalRefresh429Quiet`.
    static func cappedTokenRetryDate(_ proposed: Date?, now: Date = Date()) -> Date {
        let cap = now.addingTimeInterval(globalRefresh429Quiet)
        guard let proposed else { return cap }
        return min(proposed, cap)
    }

    /// Merge token-endpoint JSON into stored credentials blob. Exposed for tests.
    static func applyRefreshedToken(existingJSON: Data, responseJSON: Data, now: Date = Date()) -> Data? {
        guard var root = existingJSON.jsonObject,
              var oauth = root["claudeAiOauth"] as? [String: Any],
              let resp = responseJSON.jsonObject,
              let access = resp["access_token"] as? String,
              !access.isEmpty
        else { return nil }

        /// Claude Code stores expiries as epoch milliseconds.
        func expiry(_ key: String) -> Int64? {
            JSONNumber.double(resp[key]).flatMap { JSONDate.milliseconds(now.addingTimeInterval($0)) }
        }
        oauth["accessToken"] = access
        if let at = expiry("expires_in") { oauth["expiresAt"] = at }
        if let newRefresh = resp["refresh_token"] as? String, !newRefresh.isEmpty {
            oauth["refreshToken"] = newRefresh
        }
        if let at = expiry("refresh_token_expires_in")
            ?? JSONDate.epoch(resp["refresh_token_expires_at"]).flatMap(JSONDate.milliseconds)
        {
            oauth["refreshTokenExpiresAt"] = at
        }
        if let scope = resp["scope"] as? String, !scope.isEmpty {
            oauth["scopes"] = scope.split(separator: " ").map(String.init)
        }
        root["claudeAiOauth"] = oauth
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    /// Write app-owned credentials file.
    /// `false` when the file did not land (checked by read-back).
    @discardableResult
    static func persistCredentialsFile(
        creds: ClaudeCreds,
        configDir: URL,
        overwrite: Bool = false
    ) -> Bool {
        let path = configDir.appendingPathComponent(credentialsFileName, isDirectory: false)
        if !overwrite, FileManager.default.fileExists(atPath: path.path) {
            return true
        }
        func write(_ data: Data) -> Bool {
            do {
                try CredentialStore.writeSecret(data, to: path)
                return true
            } catch {
                Log.auth.error("persist vendor=claude outcome=writeFailed error=\(error.localizedDescription)")
                return false
            }
        }
        if let raw = creds.rawJSON {
            return write(raw)
        }
        var oauth: [String: Any] = ["accessToken": creds.accessToken]
        if let refresh = creds.refreshToken {
            oauth["refreshToken"] = refresh
        }
        if let plan = creds.subscriptionType {
            oauth["subscriptionType"] = plan
        }
        if let at = creds.expiresAt.flatMap(JSONDate.milliseconds) {
            oauth["expiresAt"] = at
        }
        if let at = creds.refreshExpiresAt.flatMap(JSONDate.milliseconds) {
            oauth["refreshTokenExpiresAt"] = at
        }
        if creds.longLived {
            oauth["dashIslandLongLived"] = true
        }
        let blob: [String: Any] = ["claudeAiOauth": oauth]
        guard let data = try? JSONSerialization.data(withJSONObject: blob, options: [.prettyPrinted]) else {
            return false
        }
        return write(data)
    }

    /// Decode Claude Code credential JSON (`claudeAiOauth.accessToken`, …).
    static func parseCredentialsJSON(_ data: Data) -> ClaudeCreds? {
        guard let oauth = data.jsonObject?["claudeAiOauth"] as? [String: Any],
              let access = oauth["accessToken"] as? String,
              !access.isEmpty
        else { return nil }
        let refresh = oauth["refreshToken"] as? String
        let flagged = (oauth["dashIslandLongLived"] as? Bool) == true
        var creds = ClaudeCreds(
            accessToken: access,
            refreshToken: (refresh?.isEmpty == false) ? refresh : nil,
            subscriptionType: oauth["subscriptionType"] as? String,
            expiresAt: JSONDate.epoch(oauth["expiresAt"] ?? oauth["expires_at"]),
            refreshExpiresAt: JSONDate.epoch(
                oauth["refreshTokenExpiresAt"] ?? oauth["refresh_token_expires_at"]
            ),
            longLived: flagged,
            rawJSON: data
        )
        // Infer long-lived after parse (setup-token paste without flag).
        if !creds.longLived, isLongLived(creds) {
            creds.longLived = true
        }
        return creds
    }

    /// Token-host 400/401/403 is fatal only for a spent/invalid grant.
    /// Other 400s (wrong host, HTML) should try the next URL.
    /// Our client id is fixed, so a refused client is as final as a dead grant.
    static func isFatalOAuthRefreshError(status: Int, body: String) -> Bool {
        switch TokenHostFailure.classify(status: status, body: Data(body.utf8), retryAfter: nil) {
        case .rejected, .badClient:
            return true
        case .unavailable:
            return false
        }
    }

    /// Claude Code 2.1+ scopes Keychain as
    /// `Claude Code-credentials-<sha256(CLAUDE_CONFIG_DIR)[0:8]>`.
    /// Login harvest only — never used for usage polling.
    static func scopedKeychainService(for configDir: URL) -> String {
        "\(keychainServiceBase)-\(Data(configDir.path.utf8).sha256Hex.prefix(8))"
    }

    private static func deleteScopedKeychainItem(configDir: URL) {
        let service = scopedKeychainService(for: configDir)
        // Service name is unique to this config dir hash — do not also
        // require kSecAttrAccount (CLI vs Dash can disagree on the account).
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// One-shot read after `claude auth login`. Polls pass `allowPrompt: false`
    /// so Keychain never puts up the password sheet on a timer.
    private static func readScopedKeychainCredentials(
        configDir: URL,
        allowPrompt: Bool
    ) -> ClaudeCreds? {
        let service = scopedKeychainService(for: configDir)
        let account = NSUserName()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
            kSecUseAuthenticationUI as String: allowPrompt
                ? kSecUseAuthenticationUIAllow
                : kSecUseAuthenticationUIFail,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return parseCredentialsJSON(data)
    }

    // MARK: - Usage HTTP

    /// Anthropic gates its OAuth endpoints on a CLI User-Agent. Usage and
    /// limit resets accept different ones.
    static func oauthRequest(url: URL, token: String, userAgent: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(betaHeader, forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return req
    }

    static func probeUsage(token: String, plan: String?, fetchedAt: Date) async -> UsageSnapshot {
        switch await usageBody(oauthRequest(url: usageURL, token: token, userAgent: cliUserAgent)) {
        case .failure(let error):
            return errorSnapshot(error, fetchedAt: fetchedAt)
        case .success(let data):
            // 200 body may still be a rate_limit_error.
            if let error = data.jsonObject?["error"] as? [String: Any],
               error["type"] as? String == "rate_limit_error"
            {
                return errorSnapshot(.rateLimited(retryAfter: nil), fetchedAt: fetchedAt)
            }
            return parseUsageResponse(data: data, plan: plan, fetchedAt: fetchedAt)
        }
    }

    /// Parse `/api/oauth/usage` JSON → snapshot. Exposed for unit tests.
    ///
    /// Maps `five_hour` + `seven_day` rings; promotes Fable (or first scoped
    /// model limit) to the tertiary ring; remaining scopes stay hover-only.
    static func parseUsageResponse(data: Data, plan: String?, fetchedAt: Date = Date()) -> UsageSnapshot {
        guard let obj = data.jsonObject else {
            return errorSnapshot(.parse("parse error"), fetchedAt: fetchedAt)
        }
        // JSON null / no reading is "not reported", never a real 0% (a null
        // `seven_day` used to paint a 0% week and overwrite last-good).
        // A numeric zero is a real reading. Null is not. Some responses
        // also carry the session in limits[] instead of the legacy field.
        let sessions = (obj["limits"] as? [[String: Any]] ?? []).filter { $0["kind"] as? String == "session" }
        var fiveHour = parseWindow(obj["five_hour"], kind: .fiveHour)
        if fiveHour == nil, sessions.count == 1 {
            var session = sessions[0]
            if session["utilization"] == nil { session["utilization"] = session["percent"] }
            fiveHour = parseWindow(session, kind: .fiveHour)
        }
        let week = parseWindow(obj["seven_day"], kind: .weekly)
        // Mark real zeros so a future restore can distinguish them from
        // synthetic zero placeholders persisted by earlier versions.
        if fiveHour?.usedFraction == 0 { fiveHour?.reported = true }
        var primary = fiveHour ?? week ?? WindowUsage(usedFraction: 0, kind: .fiveHour)
        if fiveHour == nil, week == nil { primary.reported = false }
        let secondary = fiveHour == nil ? nil : week
        // Malformed session fields must not authorize a weekly-only work plan.
        let weeklyOnly = week != nil && sessions.isEmpty &&
            (obj["five_hour"] == nil || obj["five_hour"] is NSNull)
        let scoped = parseScopedLimitExtras(obj["limits"])
        let tertiary = UsageRingLayout.preferredTertiary(from: scoped)
        let extras = UsageRingLayout.remainingExtras(extras: scoped, tertiary: tertiary)
        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            tertiary: tertiary,
            extras: extras,
            plan: plan,
            fetchedAt: fetchedAt,
            error: nil,
            resetPasses: parsePasses(obj["cedar_ember"]),
            claudeWeeklyOnly: weeklyOnly ? true : nil
        )
    }

    /// Model-scoped weekly limits from `limits[]` (Orca / current Anthropic shape).
    ///
    /// `is_active` only marks the *currently binding* limit — inactive Fable rows
    /// still carry a real percent/resets_at (live Max accounts often send
    /// `is_active: false` with `display_name: Fable`). Do **not** drop them.
    static func parseScopedLimitExtras(_ raw: Any?) -> [WindowUsage] {
        var out: [WindowUsage] = []
        var seen = Set<String>()
        for d in jsonObjects(raw) {
            let kind = (d["kind"] as? String)?.lowercased() ?? ""
            guard kind == "weekly_scoped" else { continue }
            let name = scopedModelDisplayName(d)
            guard let name, !name.isEmpty else { continue }
            let key = name.lowercased()
            guard !seen.contains(key) else { continue }
            guard let percent = JSONNumber.double(d["percent"]) ?? JSONNumber.double(d["utilization"]) else {
                continue
            }
            let fraction = min(1, max(0, percent / 100.0))
            let resetAt = JSONDate().date(d["resets_at"])
            seen.insert(key)
            out.append(
                WindowUsage(
                    usedFraction: fraction,
                    resetAt: resetAt,
                    kind: .weekly,
                    labelOverride: name
                )
            )
        }
        return out
    }

    private static func scopedModelDisplayName(_ d: [String: Any]) -> String? {
        if let scope = d["scope"] as? [String: Any],
           let model = scope["model"] as? [String: Any],
           let name = model["display_name"] as? String,
           !name.isEmpty
        {
            return name
        }
        if let name = d["display_name"] as? String, !name.isEmpty {
            return name
        }
        return nil
    }

    /// Anthropic returns `utilization` / `used_percentage` in [0, 100] (may be fractional).
    /// Prefer absolute token counters when present — finer burn Δ than whole-percent ticks.
    /// `nil` when the window is absent, JSON null, or carries no reading.
    static func parseWindow(_ obj: Any?, kind: UsageWindowKind) -> WindowUsage? {
        guard let d = obj as? [String: Any] else { return nil }
        return WindowUsage(
            json: d,
            percent: JSONNumber.double(d["utilization"])
                ?? JSONNumber.double(d["used_percentage"])
                ?? JSONNumber.double(d["used_percent"]),
            resetAt: JSONDate().date(d["resets_at"]),
            kind: kind
        )
    }
}

// MARK: - Process-wide Claude OAuth refresh gate

/// Managed folders with a CLI refresh ping running in the background.
/// Synchronous (lock, not actor) so a poll can reserve and check in one step.
final class CLIPingRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var until: [String: Date] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    init() {}

    func attach(_ key: String, task: Task<Void, Never>) {
        lock.lock(); defer { lock.unlock() }
        tasks[key] = task
    }

    /// Account removed: stop its ping (the child CLI is terminated by
    /// `LoginProcess` on cancellation) and free the slot.
    func cancel(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        tasks.removeValue(forKey: key)?.cancel()
        until[key] = nil
    }

    /// Reserve `key` until `date`. When a ping already runs there, keep it and
    /// return its end with `started == false`.
    func reserve(_ key: String, until date: Date, now: Date = Date()) -> (end: Date, started: Bool) {
        lock.lock(); defer { lock.unlock() }
        if let running = until[key], running > now { return (running, false) }
        until[key] = date
        return (date, true)
    }

    /// End of the ping running for `key`. A ping past its budget no longer counts.
    func runningUntil(_ key: String, now: Date = Date()) -> Date? {
        lock.lock(); defer { lock.unlock() }
        guard let end = until[key], end > now else { return nil }
        return end
    }

    func finish(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        until[key] = nil
        tasks[key] = nil
    }
}

/// Spaces oauth/token POSTs **per account** so one account's refresh never
/// starves another; a token-host 429 quiets every account. Survives restart.
actor ClaudeRefreshGate {
    private static let serverKey = "DashIsland.ClaudeRefreshNextAllowedAt"
    private static let accountsKey = "DashIsland.ClaudeRefreshNextAllowedAtByAccount"
    private let defaults: UserDefaults
    private var serverQuietUntil: Date
    private var nextAllowedAt: [String: Date]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.double(forKey: Self.serverKey)
        let parsed = stored > 0 ? Date(timeIntervalSince1970: stored) : Date.distantPast
        // Drop leftover long quiets from older builds so this launch can fetch.
        serverQuietUntil = parsed.timeIntervalSinceNow > 20 * 60 ? .distantPast : parsed
        let perAccount = defaults.dictionary(forKey: Self.accountsKey) as? [String: Double] ?? [:]
        nextAllowedAt = perAccount.mapValues { Date(timeIntervalSince1970: $0) }
            .filter { $0.value.timeIntervalSinceNow <= 20 * 60 }
    }

    /// Atomically reserve one attempt for `key`. `nil` = reserved now; else wait until date.
    func reserveAttempt(key: String, gap: TimeInterval, now: Date = Date()) -> Date? {
        if now < serverQuietUntil { return serverQuietUntil }
        if let next = nextAllowedAt[key], now < next { return next }
        nextAllowedAt[key] = now.addingTimeInterval(gap)
        persist()
        return nil
    }

    func noteAttempt(key: String, gap: TimeInterval, now: Date = Date()) {
        nextAllowedAt[key] = max(nextAllowedAt[key] ?? .distantPast, now.addingTimeInterval(gap))
        persist()
    }

    /// Token host said 429: applies to every account.
    func noteRateLimited(until: Date, now: Date = Date()) {
        let cap = now.addingTimeInterval(15 * 60)
        serverQuietUntil = max(serverQuietUntil, min(until, cap))
        persist()
    }

    private func persist() {
        defaults.set(serverQuietUntil.timeIntervalSince1970, forKey: Self.serverKey)
        defaults.set(nextAllowedAt.mapValues(\.timeIntervalSince1970), forKey: Self.accountsKey)
    }
}
