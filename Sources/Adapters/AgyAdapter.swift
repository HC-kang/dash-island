import Foundation
import os

enum AgyAdapterError: Error, Equatable, LocalizedError {
    case agyBinaryNotFound
    case spawnFailed(String)
    /// The wait ends the Terminal `agy`; a failed Add also deletes the folder.
    case loginTimeout(reauth: Bool)
    case reauthFailed(String)

    var errorDescription: String? {
        switch self {
        case .agyBinaryNotFound:
            return """
            Could not find the Antigravity CLI (`agy`). Install it, then retry:

              curl -fsSL https://antigravity.google/cli/install.sh | bash
            """
        case .spawnFailed(let message):
            return "Failed to start Antigravity login: \(message)"
        case .loginTimeout(let reauth):
            return reauth
                ? "Antigravity sign-in timed out. The stored session was kept. Choose Sign in again to retry."
                : "Antigravity sign-in timed out. The account was not added. Add it again to retry."
        case .reauthFailed(let message):
            return message
        }
    }
}

/// Antigravity CLI (`agy`) — Gemini CLI’s replacement.
///
/// Usage: `POST daily-cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels`
/// (oh-my-pi / Orca-proven). Credentials live under the managed folder as `HOME`
/// so login writes `$HOME/.gemini/…`, never the user’s default `~/.gemini`.
/// Sign-in is a visible `agy` in Terminal; reauth first extends the stored
/// session over HTTP and, like Claude, only accepts a *new* session from login.
struct AgyAdapter: VendorAdapter {
    let id: VendorID = "agy"
    let displayName = "Antigravity"
    let minPollSeconds = 300

    private static let modelsURL = URL(
        string: "https://daily-cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels"
    )!
    private static let loadCodeAssistURL = URL(
        string: "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist"
    )!
    private static let fallbackLoadCodeAssistURL = URL(
        string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist"
    )!
    private static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    private static let userAgent = "antigravity/hub/2.1.4 darwin/arm64"
    private static let credsFileName = "oauth_creds.json"
    private static let loginTimeout: TimeInterval = 180
    private static let cliUsageTimeout: TimeInterval = 25

    func beginAdd() async throws -> AddAccountResult {
        let accountID = UUID()
        let ref = accountID.uuidString
        do {
            let dir = try CredentialStore.createDirectory(for: ref)
            do {
                try await runLogin(home: dir)
                try await Self.verifyUsageAccess(home: dir)
                let short = String(ref.prefix(8))
                return AddAccountResult(vendorID: id, label: "Antigravity \(short)", credentialRef: ref)
            } catch {
                Self.clearManagedCredentials(home: dir)
                try? CredentialStore.removeDirectory(for: ref)
                throw error
            }
        } catch {
            try? CredentialStore.removeDirectory(for: ref)
            throw error
        }
    }

    func reauthenticate(_ ref: CredentialRef) async throws -> CredentialRef {
        let dir = try CredentialStore.createDirectory(for: ref)
        let prior = Self.readCredentials(home: dir)
        do {
            // Extend the stored session first: no Terminal while the stored session works.
            var cliChecked = false
            if Self.readCLITokenFile(home: dir) != nil,
               let binary = Self.locateAgyBinary()
            {
                switch await Self.probeUsageViaCLI(binary: binary, home: dir, fetchedAt: Date()) {
                case .snapshot(let snap):
                    cliChecked = true
                    if Self.usageSmokeDecision(snap) != .reject { return ref }
                    Log.auth.info("reauth vendor=agy step=login reason=cliUsageRejected")
                case .unsupportedCommand:
                    break
                }
            }
            if !cliChecked, let prior, let refresh = prior.refreshToken, !refresh.isEmpty {
                switch await Self.refreshAccessToken(refresh) {
                case .success(let access, let rotated, let expiresIn):
                    let next = Self.extended(prior, access: access, rotated: rotated, expiresIn: expiresIn)
                    try Self.persistCredentialsFile(next, home: dir)
                    let snap = await Self.probeUsage(token: next.accessToken, home: dir, fetchedAt: Date())
                    if Self.usageSmokeDecision(snap) != .reject { return ref }
                    Log.auth.info("reauth vendor=agy step=login reason=usageRejected")
                case .failed:
                    // Token host busy: the session is still ours, polls retry.
                    return ref
                case .invalidGrant:
                    Log.auth.info("reauth vendor=agy step=login reason=invalidGrant")
                case .clientRejected:
                    // No known client extends this session; only a new sign-in helps.
                    Log.auth.info("reauth vendor=agy step=login reason=clientRejected")
                }
            }
            // A stored session makes `agy` start signed in, so the user could
            // never switch accounts. Keep it aside until the new one is accepted.
            let stash = CredentialStore.PriorFiles.stash(Self.sessionFiles(home: dir))
            do {
                try await runLogin(
                    home: dir,
                    priorAccessToken: prior?.accessToken,
                    priorRefreshToken: prior?.refreshToken
                )
                try await Self.verifyUsageAccess(home: dir)
                stash.discard()
                return ref
            } catch {
                stash.restore()
                throw error
            }
        } catch {
            throw Self.reauthError(error)
        }
    }

    /// Reauth failure as shown to the user. Reauth keeps the stored session,
    /// so its timeout copy is not Add's.
    static func reauthError(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if case AgyAdapterError.loginTimeout = error { return AgyAdapterError.loginTimeout(reauth: true) }
        if let error = error as? AgyAdapterError { return error }
        return AgyAdapterError.reauthFailed(error.localizedDescription)
    }

    func fetchUsage(_ ref: CredentialRef) async -> UsageSnapshot {
        let now = Date()
        let dir = CredentialStore.directoryURL(for: ref)
        guard Self.readCredentials(home: dir) != nil else {
            return Self.errorSnapshot(.authRequired, fetchedAt: now)
        }
        if Self.readCLITokenFile(home: dir) != nil,
           let binary = Self.locateAgyBinary()
        {
            switch await Self.probeUsageViaCLI(binary: binary, home: dir, fetchedAt: now) {
            case .snapshot(let snap):
                return snap
            case .unsupportedCommand:
                Log.auth.info("usage vendor=agy fallback=http reason=unsupportedCLICommand")
            }
        }
        switch await Self.freshCredentials(home: dir) {
        case .ok(let creds):
            return await Self.probeUsage(token: creds.accessToken, home: dir, fetchedAt: now)
        case .needsReauth:
            return Self.errorSnapshot(.authRequired, fetchedAt: now)
        case .retryLater:
            return Self.errorSnapshot(
                .unavailable("token refresh failed — retrying"),
                fetchedAt: now
            )
        }
    }

    enum UsageSmokeDecision: Equatable {
        case pass
        case reject
        case softKeep
    }

    static func usageSmokeDecision(_ snapshot: UsageSnapshot) -> UsageSmokeDecision {
        guard let err = snapshot.error else { return .pass }
        switch err {
        case .authRequired:
            return .reject
        case .rateLimited, .network, .parse, .unavailable:
            return .softKeep
        }
    }

    static func isFresh(_ creds: AgyCreds, slack: TimeInterval = 60) -> Bool {
        guard !creds.accessToken.isEmpty else { return false }
        guard let exp = creds.expiryDate else { return true }
        return exp.timeIntervalSinceNow > slack
    }

    static func verifyUsageAccess(home: URL) async throws {
        guard readCredentials(home: home) != nil else {
            throw AgyAdapterError.reauthFailed("No credentials written.")
        }
        let snap: UsageSnapshot
        if readCLITokenFile(home: home) != nil,
           let binary = locateAgyBinary(),
           case .snapshot(let cliSnap) = await probeUsageViaCLI(binary: binary, home: home, fetchedAt: Date())
        {
            snap = cliSnap
        } else {
            let creds: AgyCreds
            switch await freshCredentials(home: home) {
            case .ok(let live):
                creds = live
            case .needsReauth:
                throw AgyAdapterError.reauthFailed(
                    "Google refresh token was revoked. Sign in with agy, then retry."
                )
            case .retryLater:
                throw AgyAdapterError.reauthFailed(
                    "Token refresh failed. Try Sign in again in a moment."
                )
            }
            snap = await probeUsage(token: creds.accessToken, home: home, fetchedAt: Date())
        }
        switch usageSmokeDecision(snap) {
        case .pass:
            return
        case .softKeep:
            Log.auth.info("smoke-test vendor=agy outcome=soft error=\(String(describing: snap.error))")
        case .reject:
            throw AgyAdapterError.reauthFailed(
                """
                Token rejected by Google. Use Sign in again → browser sign-in:
                  HOME='\(home.path)' AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1 agy login
                """
            )
        }
    }

    /// Every file that holds this account's session: ours and the CLI's (legacy + unified).
    static func sessionFiles(home: URL) -> [URL] {
        [
            home.appendingPathComponent(".gemini", isDirectory: true)
                .appendingPathComponent(credsFileName, isDirectory: false),
            home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
                .appendingPathComponent(credsFileName, isDirectory: false),
            home.appendingPathComponent(credsFileName, isDirectory: false),
            home.appendingPathComponent(cliTokenPath, isDirectory: false),
            home.appendingPathComponent(cliUnifiedTokenPath, isDirectory: false),
            home.appendingPathComponent(unifiedSessionFlagPath, isDirectory: false),
        ]
    }

    static func clearManagedCredentials(home: URL) {
        let fm = FileManager.default
        for path in sessionFiles(home: home) where fm.fileExists(atPath: path.path) {
            try? fm.removeItem(at: path)
        }
        CredentialStore.removeLastGoodUsage(inDirectory: home)
        Log.auth.info("clearCreds vendor=agy ref=\(String(home.lastPathComponent.prefix(8)))")
    }

    static func isAcceptableLogin(
        _ creds: AgyCreds,
        priorAccessToken: String?,
        priorRefreshToken: String? = nil
    ) -> Bool {
        guard !creds.accessToken.isEmpty else { return false }
        if let priorAccessToken, !priorAccessToken.isEmpty,
           creds.accessToken == priorAccessToken
        {
            return false
        }
        if let priorRefreshToken, !priorRefreshToken.isEmpty,
           let harvested = creds.refreshToken, harvested == priorRefreshToken
        {
            return false
        }
        return true
    }

    /// Visible `agy` sign-in in Terminal with `HOME` = the managed folder.
    /// `agy` without a TTY never shows its sign-in UI, and the old hidden
    /// `agy --print` ran against the *global* session, so Add waited 3 minutes
    /// for a file that never came. No model request runs on this path.
    private func runLogin(
        home: URL,
        priorAccessToken: String? = nil,
        priorRefreshToken: String? = nil
    ) async throws {
        guard let binary = Self.locateAgyBinary() else {
            throw AgyAdapterError.agyBinaryNotFound
        }
        do {
            try await Self.launchVisibleLogin(binary: binary, home: home)
            let creds = try await Self.waitForLogin(
                home: home,
                priorAccessToken: priorAccessToken,
                priorRefreshToken: priorRefreshToken,
                timeout: Self.loginTimeout
            )
            try Self.persistCredentialsFile(creds, home: home)
            Self.removeLoginScript(home: home)
        } catch {
            // Cancel / timeout: end the Terminal `agy` so it cannot finish a
            // sign-in into a folder we are about to restore or delete.
            Self.stopVisibleLogin(home: home)
            throw error
        }
    }

    /// Poll the managed files until `agy` writes a *new*, unexpired session.
    /// The prior session (same access or refresh token) never counts.
    static func waitForLogin(
        home: URL,
        priorAccessToken: String?,
        priorRefreshToken: String?,
        timeout: TimeInterval,
        pollNanos: UInt64 = 1_000_000_000
    ) async throws -> AgyCreds {
        let deadline = Date().addingTimeInterval(timeout)
        var sawLoginPID = false
        var exitedPollsWithoutCreds = 0
        var latestAcceptableCreds: AgyCreds?
        while true {
            let pid = readLoginPID(home: home)
            if pid != nil { sawLoginPID = true }
            let loginAlive = pid.map(isProcessAlive) ?? false

            if let creds = readCredentials(home: home),
               isFresh(creds),
               isAcceptableLogin(
                   creds,
                   priorAccessToken: priorAccessToken,
                   priorRefreshToken: priorRefreshToken
               )
            {
                latestAcceptableCreds = creds
                // When launched via `agy login`, wait for the command to finish
                // plan selection / final writes before returning the credentials.
                if !loginAlive {
                    return creds
                }
            } else if sawLoginPID && !loginAlive {
                exitedPollsWithoutCreds += 1
                if exitedPollsWithoutCreds >= 2 {
                    throw AgyAdapterError.reauthFailed(
                        "Antigravity sign-in ended before completing. Check the Terminal window and try again."
                    )
                }
            }
            if Date() >= deadline {
                if let creds = latestAcceptableCreds, isFresh(creds) {
                    return creds
                }
                // Reauth turns this into its own copy (`reauthError`).
                throw AgyAdapterError.loginTimeout(reauth: false)
            }
            try await Task.sleep(nanoseconds: pollNanos)
        }
    }

    static func extended(
        _ creds: AgyCreds,
        access: String,
        rotated: String?,
        expiresIn: Int?
    ) -> AgyCreds {
        var next = creds
        next.accessToken = access
        if let rotated, !rotated.isEmpty { next.refreshToken = rotated }
        if let expiresIn {
            next.expiryDate = Date().addingTimeInterval(TimeInterval(expiresIn))
        }
        return next
    }

    /// Later expiry wins. CLI login writes `antigravity-oauth-token` and
    /// Keychain; `oauth_creds.json` is often a stale harvest.
    static func preferFresher(_ candidates: AgyCreds?...) -> AgyCreds? {
        candidates.compactMap { $0 }.filter { !$0.accessToken.isEmpty }
            .max { a, b in
                (a.expiryDate ?? .distantPast) < (b.expiryDate ?? .distantPast)
            }
    }

    /// Copy the freshest managed store (CLI token file) into oauth_creds.json.
    /// File only: Keychain reads popped a password sheet on every poll.
    static func syncManagedCredentials(home: URL) {
        guard let live = readCredentials(home: home) else { return }
        if let file = readOAuthCredsJSONFile(home: home),
           file.accessToken == live.accessToken,
           (file.expiryDate ?? .distantPast) >= (live.expiryDate ?? .distantPast)
        {
            return
        }
        try? persistCredentialsFile(live, home: home)
    }

    static func parseKeychainBlob(_ data: Data) -> AgyCreds? {
        let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let payload: Data
        if raw.hasPrefix("go-keyring-base64:") {
            let b64 = String(raw.dropFirst("go-keyring-base64:".count))
            guard let decoded = Data(base64Encoded: b64) else { return nil }
            payload = decoded
        } else if let decoded = Data(base64Encoded: raw) {
            payload = decoded
        } else {
            payload = data
        }
        if let nested = parseOAuthCredsJSON(payload) { return nested }
        guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            return nil
        }
        let token = (obj["token"] as? [String: Any]) ?? obj
        guard let access = token["access_token"] as? String, !access.isEmpty else { return nil }
        let refresh = token["refresh_token"] as? String
        let expiry: Date?
        if let s = token["expiry"] as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            expiry = iso.date(from: s) ?? plain.date(from: s)
        } else {
            expiry = nil
        }
        return AgyCreds(
            accessToken: access,
            refreshToken: (refresh?.isEmpty == false) ? refresh : nil,
            expiryDate: expiry
        )
    }

    private static let loginScriptName = ".dash-island-agy-login.command"
    private static let loginPIDName = ".dash-island-agy-login.pid"

    /// TTY login in Terminal.app via `agy login` with file-only token storage.
    /// The script records its PID (`exec` keeps it) so Cancel can end `agy`.
    static func launchVisibleLogin(binary: String, home: URL) async throws {
        let script = home.appendingPathComponent(loginScriptName)
        let pidFile = home.appendingPathComponent(loginPIDName)
        try? FileManager.default.removeItem(at: pidFile)
        let body = """
        #!/bin/zsh
        export HOME=\(shellEscape(home.path))
        export AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1
        unset GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_APPLICATION_CREDENTIALS
        echo $$ > \(shellEscape(pidFile.path))
        echo "Dash Island — sign in to Antigravity, then close this window."
        exec \(shellEscape(binary)) login
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: script.path
        )
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-a", "Terminal", script.path]
        // Cancelled while we got here: do not open a Terminal login nobody waits for.
        try Task.checkCancellation()
        do {
            try task.run()
        } catch {
            throw AgyAdapterError.spawnFailed(error.localizedDescription)
        }
        guard await LoginProcess.waitForExit(task, timeout: 15),
              task.terminationStatus == 0
        else {
            throw AgyAdapterError.spawnFailed("open Terminal failed")
        }
        Log.auth.info("login vendor=agy step=terminal")
    }

    private static func readLoginPID(home: URL) -> Int32? {
        let pidFile = home.appendingPathComponent(loginPIDName)
        guard let raw = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1
        else { return nil }
        return pid
    }

    private static func isProcessAlive(_ pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// End the Terminal `agy` of a cancelled or failed login.
    static func stopVisibleLogin(home: URL) {
        if let pid = readLoginPID(home: home) {
            kill(pid, SIGTERM)
        }
        removeLoginScript(home: home)
    }

    private static func removeLoginScript(home: URL) {
        try? FileManager.default.removeItem(at: home.appendingPathComponent(loginPIDName))
        try? FileManager.default.removeItem(at: home.appendingPathComponent(loginScriptName))
    }

    private static func shellEscape(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    struct AgyCreds: Equatable {
        var accessToken: String
        var refreshToken: String?
        var expiryDate: Date?
    }

    static func readCredentials(home: URL) -> AgyCreds? {
        preferFresher(
            readCLITokenFile(home: home),
            readOAuthCredsJSONFile(home: home)
        )
    }

    static func readOAuthCredsJSONFile(home: URL) -> AgyCreds? {
        let candidates = [
            home.appendingPathComponent(".gemini", isDirectory: true)
                .appendingPathComponent(credsFileName, isDirectory: false),
            home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
                .appendingPathComponent(credsFileName, isDirectory: false),
            home.appendingPathComponent(credsFileName, isDirectory: false),
        ]
        for path in candidates {
            if let data = try? Data(contentsOf: path),
               let creds = parseOAuthCredsJSON(data)
            {
                return creds
            }
        }
        return nil
    }

    private static let cliTokenPath = ".gemini/antigravity-cli/antigravity-oauth-token"
    private static let cliUnifiedTokenPath = ".gemini/antigravity-cli/antigravity-oauth-token-unified"
    private static let unifiedSessionFlagPath = ".gemini/antigravity-unified-session"

    static func readCLITokenFile(home: URL) -> AgyCreds? {
        preferFresher(
            readCLITokenFile(home: home, relativePath: cliUnifiedTokenPath),
            readCLITokenFile(home: home, relativePath: cliTokenPath)
        )
    }

    private static func readCLITokenFile(home: URL, relativePath: String) -> AgyCreds? {
        let path = home.appendingPathComponent(relativePath, isDirectory: false)
        guard let data = try? Data(contentsOf: path) else { return nil }
        return parseKeychainBlob(data)
    }

    static func parseOAuthCredsJSON(_ data: Data) -> AgyCreds? {
        guard let blob = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = blob["access_token"] as? String,
              !access.isEmpty
        else { return nil }
        let refresh = blob["refresh_token"] as? String
        let expiry: Date?
        if let ms = blob["expiry_date"] as? Double {
            expiry = Date(timeIntervalSince1970: ms / 1000)
        } else if let ms = blob["expiry_date"] as? Int {
            expiry = Date(timeIntervalSince1970: Double(ms) / 1000)
        } else {
            expiry = nil
        }
        return AgyCreds(
            accessToken: access,
            refreshToken: (refresh?.isEmpty == false) ? refresh : nil,
            expiryDate: expiry
        )
    }

    static func persistCredentialsFile(_ creds: AgyCreds, home: URL) throws {
        let dir = home.appendingPathComponent(".gemini", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var blob: [String: Any] = ["access_token": creds.accessToken]
        if let refresh = creds.refreshToken { blob["refresh_token"] = refresh }
        if let expiry = creds.expiryDate {
            blob["expiry_date"] = expiry.timeIntervalSince1970 * 1000
        }
        let data = try JSONSerialization.data(withJSONObject: blob, options: [.prettyPrinted])
        let path = dir.appendingPathComponent(credsFileName, isDirectory: false)
        try CredentialStore.writeSecret(data, to: path)
    }

    enum CLIUsageOutcome {
        case snapshot(UsageSnapshot)
        case unsupportedCommand
    }

    /// Run `agy --no-server usage --json` in the managed HOME with file-only
    /// token storage so `agy` handles unified/legacy token refresh and fetches
    /// the current grouped quota summary directly.
    static func probeUsageViaCLI(
        binary: String,
        home: URL,
        fetchedAt: Date,
        timeout: TimeInterval = cliUsageTimeout
    ) async -> CLIUsageOutcome {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: binary)
        task.arguments = ["--no-server", "usage", "--json"]
        task.currentDirectoryURL = home
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
        env.removeValue(forKey: "GEMINI_API_KEY")
        env.removeValue(forKey: "GOOGLE_API_KEY")
        env.removeValue(forKey: "GOOGLE_APPLICATION_CREDENTIALS")
        task.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = outPipe
        task.standardError = errPipe

        do {
            try task.run()
        } catch {
            return .snapshot(errorSnapshot(.unavailable("agy launch failed"), fetchedAt: fetchedAt))
        }

        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        let outBox = PipeDataBox()
        let errBox = PipeDataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(outHandle.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.set(errHandle.readDataToEndOfFile())
            group.leave()
        }

        let exited = await LoginProcess.waitForExit(task, timeout: timeout)
        if !exited {
            try? outHandle.close()
            try? errHandle.close()
            if Task.isCancelled {
                return .snapshot(errorSnapshot(.unavailable("cancelled"), fetchedAt: fetchedAt))
            }
            return .snapshot(errorSnapshot(.network("agy usage timed out"), fetchedAt: fetchedAt))
        }
        await waitForGroup(group, timeoutSeconds: 2)
        let stdout = outBox.get()
        let stderr = errBox.get()

        if task.terminationStatus == 0 {
            let snap = parseCLIUsageResponse(data: stdout, fetchedAt: fetchedAt)
            if snap.error == nil {
                syncManagedCredentials(home: home)
            }
            return .snapshot(snap)
        }
        return classifyCLIUsageFailure(
            status: task.terminationStatus,
            stdout: stdout,
            stderr: stderr,
            fetchedAt: fetchedAt
        )
    }

    private static func waitForGroup(_ group: DispatchGroup, timeoutSeconds: Double) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable () -> Void = {
                let shouldResume = resumed.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldResume { continuation.resume() }
            }
            group.notify(queue: .global(qos: .utility), execute: finish)
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + timeoutSeconds,
                execute: finish
            )
        }
    }

    private final class PipeDataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func set(_ value: Data) {
            lock.lock()
            data = value
            lock.unlock()
        }
        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    static func classifyCLIUsageFailure(
        status: Int32,
        stdout: Data,
        stderr: Data,
        fetchedAt: Date = Date()
    ) -> CLIUsageOutcome {
        let combined = [
            String(data: stderr, encoding: .utf8) ?? "",
            String(data: stdout, encoding: .utf8) ?? "",
        ]
        .joined(separator: "\n")
        .lowercased()

        if combined.contains("unknown command") || combined.contains("flag provided but not defined") {
            return .unsupportedCommand
        }
        let authMarkers = [
            "please sign in",
            "not signed in",
            "not logged in",
            "invalid_grant",
            "unauthenticated",
            "unauthorized",
            "re-authenticate",
            "token expired",
            "run 'agy login'",
            "run `agy login`",
        ]
        if authMarkers.contains(where: { combined.contains($0) }) {
            return .snapshot(errorSnapshot(.authRequired, fetchedAt: fetchedAt))
        }
        if combined.contains("429") || combined.contains("rate limit")
            || combined.contains("resource_exhausted") || combined.contains("too many requests")
        {
            return .snapshot(errorSnapshot(.rateLimited(retryAfter: nil), fetchedAt: fetchedAt))
        }
        if combined.contains("deadline exceeded") || combined.contains("timed out")
            || combined.contains("no such host") || combined.contains("connection refused")
            || combined.contains("network is unreachable")
        {
            return .snapshot(errorSnapshot(.network("agy usage network error"), fetchedAt: fetchedAt))
        }
        Log.auth.warn("usage vendor=agy cliExit=\(status)")
        return .snapshot(errorSnapshot(.unavailable("agy usage failed (exit \(status))"), fetchedAt: fetchedAt))
    }

    /// Parse `agy usage --json` output into rings and hover windows.
    static func parseCLIUsageResponse(data: Data, fetchedAt: Date = Date()) -> UsageSnapshot {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return errorSnapshot(.parse("invalid agy usage JSON"), fetchedAt: fetchedAt)
        }
        if let status = obj["status"] as? String,
           !status.isEmpty,
           status.uppercased() != "SUCCESS"
        {
            let errText = ((obj["error"] as? String) ?? (obj["response"] as? String) ?? "").lowercased()
            if errText.contains("sign in") || errText.contains("unauthenticated") || errText.contains("invalid_grant") {
                return errorSnapshot(.authRequired, fetchedAt: fetchedAt)
            }
            return errorSnapshot(.unavailable("agy usage status: \(status)"), fetchedAt: fetchedAt)
        }

        let payload: [String: Any]
        if let command = obj["command"] as? [String: Any],
           let commandData = command["data"] as? [String: Any]
        {
            payload = commandData
        } else {
            payload = obj
        }

        guard let groups = payload["groups"] as? [[String: Any]] else {
            return errorSnapshot(.parse("missing usage groups"), fetchedAt: fetchedAt)
        }

        struct Candidate {
            let order: Int
            let groupName: String
            let window: WindowUsage
        }

        var candidates: [Candidate] = []
        var order = 0
        for group in groups {
            let groupName = (group["name"] as? String)
                ?? (group["displayName"] as? String)
                ?? ""
            let buckets = (group["buckets"] as? [[String: Any]]) ?? []
            let multiBucket = buckets.count > 1
            for bucket in buckets {
                guard let remaining = cliRemainingFraction(bucket), remaining.isFinite else { continue }
                let used = min(1, max(0, 1 - remaining))
                let kind = cliBucketKind(bucket)
                let reset = parseResetTime(bucket["reset_time"] ?? bucket["resetTime"])
                let bucketID = (bucket["id"] as? String) ?? (bucket["bucketId"] as? String)
                let bucketName = (bucket["name"] as? String) ?? (bucket["displayName"] as? String)
                let label: String
                if !groupName.isEmpty {
                    if multiBucket, kind != .unknown {
                        label = "\(groupName) \(kind.shortLabel)"
                    } else if multiBucket, let bucketName, !bucketName.isEmpty {
                        label = "\(groupName) (\(bucketName))"
                    } else {
                        label = groupName
                    }
                } else {
                    label = bucketName ?? bucketID ?? kind.shortLabel
                }
                var window = WindowUsage(usedFraction: used, resetAt: reset, kind: kind, labelOverride: label)
                window.burnModelID = bucketID ?? "\(groupName):\(kind.rawValue)"
                candidates.append(Candidate(order: order, groupName: groupName, window: window))
                order += 1
            }
        }

        func kindRank(_ kind: UsageWindowKind) -> Int {
            switch kind {
            case .fiveHour: return 0
            case .weekly: return 1
            case .monthly: return 2
            case .unknown: return 3
            }
        }

        candidates.sort { a, b in
            if abs(a.window.usedFraction - b.window.usedFraction) > 0.000_001 {
                return a.window.usedFraction > b.window.usedFraction
            }
            let ra = kindRank(a.window.kind)
            let rb = kindRank(b.window.kind)
            if ra != rb { return ra < rb }
            return a.order < b.order
        }

        guard let first = candidates.first else {
            var empty = WindowUsage(usedFraction: 0, kind: .unknown)
            empty.reported = false
            return UsageSnapshot(primary: empty, plan: "agy", fetchedAt: fetchedAt)
        }

        let remaining = Array(candidates.dropFirst())
        let secondaryCandidate: Candidate?
        if first.window.kind == .weekly {
            secondaryCandidate = remaining.first(where: { $0.groupName == first.groupName && $0.window.kind == .fiveHour })
                ?? remaining.first(where: { $0.window.kind == .fiveHour })
        } else {
            secondaryCandidate = remaining.first(where: { $0.groupName == first.groupName && $0.window.kind == .weekly })
                ?? remaining.first(where: { $0.window.kind == .weekly })
        }

        let rest = remaining
            .filter { $0.order != secondaryCandidate?.order }
            .map(\.window)
        let tertiary = UsageRingLayout.preferredTertiary(from: rest)
        return UsageSnapshot(
            primary: first.window,
            secondary: secondaryCandidate?.window,
            tertiary: tertiary,
            extras: UsageRingLayout.remainingExtras(extras: rest, tertiary: tertiary),
            plan: "agy",
            fetchedAt: fetchedAt
        )
    }

    private static func cliRemainingFraction(_ bucket: [String: Any]) -> Double? {
        if let n = bucket["remaining_fraction"] as? Double { return n }
        if let n = bucket["remaining_fraction"] as? Int { return Double(n) }
        if let n = bucket["remainingFraction"] as? Double { return n }
        if let n = bucket["remainingFraction"] as? Int { return Double(n) }
        if bucket["disabled"] as? Bool == true { return nil }
        return (bucket["reset_time"] != nil || bucket["resetTime"] != nil) ? 0 : nil
    }

    private static func cliBucketKind(_ bucket: [String: Any]) -> UsageWindowKind {
        let source = [
            bucket["window"] as? String,
            bucket["id"] as? String,
            bucket["name"] as? String,
        ]
        .compactMap { $0 }
        .joined(separator: " ")
        .lowercased()
        if source.contains("5h") || source.contains("5-hour") || source.contains("five hour") || source.contains("five_hour") {
            return .fiveHour
        }
        if source.contains("week") || source.contains("7d") { return .weekly }
        if source.contains("month") { return .monthly }
        return .unknown
    }

    /// `fetchAvailableModels` → rings. Dedupes repeated observations only within a model.
    static func parseAvailableModelsResponse(data: Data, fetchedAt: Date = Date()) -> UsageSnapshot {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = obj["models"] as? [String: Any]
        else {
            return errorSnapshot(.parse("missing models"), fetchedAt: fetchedAt)
        }

        var windows: [WindowUsage] = []
        var seen = Set<String>()
        for (modelId, raw) in models.sorted(by: { $0.key < $1.key }) {
            guard let info = raw as? [String: Any] else { continue }
            for quota in quotaInfos(from: info) {
                guard let remaining = remainingFraction(quota), remaining.isFinite else { continue }
                let used = min(1, max(0, 1 - remaining))
                let kind = windowKind(quota)
                let reset = parseResetTime(quota["resetTime"])
                let label = (info["displayName"] as? String)
                    ?? shortModelLabel(modelId)
                let key = "\(modelId)-\(Int((used * 1000).rounded()))-\(kind.rawValue)-\(reset?.timeIntervalSince1970 ?? 0)"
                if seen.contains(key) { continue }
                seen.insert(key)
                var window = WindowUsage(usedFraction: used, resetAt: reset, kind: kind, labelOverride: label)
                window.burnModelID = modelId
                windows.append(window)
            }
        }
        windows.sort { $0.usedFraction > $1.usedFraction }
        guard let primary = windows.first else {
            // No quota at all is "not reported", never a real 0%.
            var empty = WindowUsage(usedFraction: 0, kind: .unknown)
            empty.reported = false
            return UsageSnapshot(primary: empty, plan: "agy", fetchedAt: fetchedAt)
        }
        let extras = Array(windows.dropFirst())
        let weekly = extras.first(where: { $0.kind == .weekly })
        let rest = extras.filter { $0 != weekly }
        let tertiary = UsageRingLayout.preferredTertiary(from: rest)
        return UsageSnapshot(
            primary: primary,
            secondary: weekly,
            tertiary: tertiary,
            extras: UsageRingLayout.remainingExtras(extras: rest, tertiary: tertiary),
            plan: "agy",
            fetchedAt: fetchedAt
        )
    }

    static func probeUsage(token: String, home: URL? = nil, fetchedAt: Date) async -> UsageSnapshot {
        do {
            let project = try await loadProjectID(token: token, home: home)
            var req = URLRequest(url: modelsURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 12
            req.httpBody = try JSONSerialization.data(withJSONObject: ["project": project])
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return errorSnapshot(.network("bad response"), fetchedAt: fetchedAt)
            }
            switch http.statusCode {
            case 200:
                return parseAvailableModelsResponse(data: data, fetchedAt: fetchedAt)
            case 401, 403:
                return errorSnapshot(.authRequired, fetchedAt: fetchedAt)
            case 429:
                return errorSnapshot(.rateLimited(retryAfter: retryAfterDate(from: http)), fetchedAt: fetchedAt)
            default:
                return errorSnapshot(.network("HTTP \(http.statusCode)"), fetchedAt: fetchedAt)
            }
        } catch let error as CodeAssistError {
            switch error {
            case .http(let status) where status == 401 || status == 403:
                return errorSnapshot(.authRequired, fetchedAt: fetchedAt)
            case .http(let status):
                return errorSnapshot(.unavailable("loadCodeAssist HTTP \(status)"), fetchedAt: fetchedAt)
            case .noProject:
                return errorSnapshot(.unavailable("Antigravity project ID not found"), fetchedAt: fetchedAt)
            }
        } catch {
            if (error as NSError).domain == NSURLErrorDomain {
                return errorSnapshot(.network(error.localizedDescription), fetchedAt: fetchedAt)
            }
            return errorSnapshot(.unavailable(error.localizedDescription), fetchedAt: fetchedAt)
        }
    }

    enum FreshResult {
        case ok(AgyCreds)
        case needsReauth
        case retryLater
    }

    /// Extend from the file's refresh_token. Never spawn `agy` or touch Keychain.
    /// `refresh` defaults to the clients embedded in `agy`; tests pass their own.
    static func freshCredentials(
        home: URL,
        refresh refreshAccess: ((String) async -> TokenRefreshResult)? = nil
    ) async -> FreshResult {
        syncManagedCredentials(home: home)
        guard var creds = readCredentials(home: home) else { return .needsReauth }
        if isFresh(creds, slack: 5 * 60) { return .ok(creds) }
        guard let refresh = creds.refreshToken, !refresh.isEmpty else {
            return .needsReauth
        }
        let result = if let refreshAccess { await refreshAccess(refresh) } else { await refreshAccessToken(refresh) }
        switch result {
        case .success(let access, let rotated, let expiresIn):
            creds = extended(creds, access: access, rotated: rotated, expiresIn: expiresIn)
            do {
                try persistCredentialsFile(creds, home: home)
            } catch {
                Log.auth.error("refresh vendor=agy outcome=writeFailed error=\(error.localizedDescription)")
                return .retryLater
            }
            return .ok(creds)
        case .invalidGrant:
            return .needsReauth
        case .failed, .clientRejected:
            // A refused client stays soft here: Reauthenticate signs in again.
            return .retryLater
        }
    }

    enum TokenRefreshResult: Equatable {
        case success(access: String, refresh: String?, expiresIn: Int?)
        case invalidGrant
        /// Every known client id / secret was refused, or `agy` had none.
        /// No retry extends this session.
        case clientRejected
        /// Network, 429, 5xx: the session may still be fine.
        case failed
    }

    private static func refreshAccessToken(_ refreshToken: String) async -> TokenRefreshResult {
        if let working = oauthCache.withLock({ $0.working }) {
            let result = await refreshAccessToken(
                refreshToken,
                clientID: working.id,
                clientSecret: working.secret
            )
            // The cached pair is the last account's; this one may use another.
            guard result == .clientRejected else { return result }
        }
        let binary = loadBinaryOAuth()
        return await refreshAccessToken(refreshToken, ids: binary.ids, secrets: binary.secrets)
    }

    /// Try each embedded pair. A dead grant wins over a busy host, and a busy
    /// host over a refused client: only when every pair refused the client is
    /// the session beyond HTTP refresh.
    static func refreshAccessToken(
        _ refreshToken: String,
        ids: [String],
        secrets: [String]
    ) async -> TokenRefreshResult {
        guard !ids.isEmpty, !secrets.isEmpty else {
            Log.auth.warn("refresh vendor=agy outcome=clientRejected reason=oauthClientNotFound")
            return .clientRejected
        }
        var sawDeadGrant = false
        var sawBusyHost = false
        for id in ids {
            for secret in secrets {
                let result = await refreshAccessToken(
                    refreshToken,
                    clientID: id,
                    clientSecret: secret
                )
                switch result {
                case .success:
                    oauthCache.withLock { $0.working = OAuthClient(id: id, secret: secret) }
                    return result
                case .invalidGrant:
                    sawDeadGrant = true
                case .failed:
                    sawBusyHost = true
                case .clientRejected:
                    continue
                }
            }
        }
        if sawDeadGrant { return .invalidGrant }
        return sawBusyHost ? .failed : .clientRejected
    }

    private static func refreshAccessToken(
        _ refreshToken: String,
        clientID: String,
        clientSecret: String
    ) async -> TokenRefreshResult {
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let form = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        func enc(_ s: String) -> String {
            s.addingPercentEncoding(withAllowedCharacters: form) ?? s
        }
        let body = [
            "client_id=\(enc(clientID))",
            "client_secret=\(enc(clientSecret))",
            "refresh_token=\(enc(refreshToken))",
            "grant_type=refresh_token",
        ].joined(separator: "&")
        req.httpBody = body.data(using: .utf8)
        req.timeoutInterval = 12
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200,
               let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let access = obj["access_token"] as? String, !access.isEmpty
            {
                let rotated = obj["refresh_token"] as? String
                let expiresIn = obj["expires_in"] as? Int
                    ?? (obj["expires_in"] as? Double).map { Int($0) }
                return .success(access: access, refresh: rotated, expiresIn: expiresIn)
            }
            // Wrong client pair (invalid_client) tries the next one; a busy host
            // retries later. A dead grant, or a client that no pair replaces,
            // needs a new sign-in.
            switch TokenHostFailure.classify(status: status, body: data, retryAfter: nil) {
            case .rejected:
                Log.auth.warn("refresh vendor=agy outcome=invalid_grant http=\(status)")
                return .invalidGrant
            case .badClient:
                Log.auth.warn("refresh vendor=agy outcome=badClient http=\(status)")
                return .clientRejected
            case .unavailable:
                Log.auth.warn("refresh vendor=agy http=\(status)")
                return .failed
            }
        } catch {
            Log.auth.warn("refresh vendor=agy outcome=failed error=\(error.localizedDescription)")
            return .failed
        }
    }

    /// `loadCodeAssist` failure, typed: 401/403 used to be found by substring.
    enum CodeAssistError: Error, Equatable {
        case http(Int)
        case noProject
    }

    private static func loadProjectID(token: String, home: URL?) async throws -> String {
        if let home, let cached = readCachedProjectID(home: home) {
            return cached
        }
        var lastError: CodeAssistError = .noProject
        for url in [loadCodeAssistURL, fallbackLoadCodeAssistURL] {
            do {
                let project = try await fetchProjectID(from: url, token: token)
                if let home { writeCachedProjectID(project, home: home) }
                return project
            } catch let error as CodeAssistError {
                lastError = error
                if case .http(let status) = error, status == 401 || status == 403 {
                    throw error
                }
            }
        }
        throw lastError
    }

    private static func fetchProjectID(from url: URL, token: String) async throws -> String {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 12
        req.httpBody = try JSONSerialization.data(
            withJSONObject: [
                "metadata": [
                    "ideType": "ANTIGRAVITY",
                    "platform": "PLATFORM_UNSPECIFIED",
                    "pluginType": "GEMINI",
                ]
            ]
        )
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CodeAssistError.http(0)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CodeAssistError.http(http.statusCode)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CodeAssistError.noProject
        }
        if let s = obj["cloudaicompanionProject"] as? String, !s.isEmpty {
            return s
        }
        if let wrapped = obj["cloudaicompanionProject"] as? [String: Any],
           let s = wrapped["id"] as? String, !s.isEmpty
        {
            return s
        }
        throw CodeAssistError.noProject
    }

    private static func cachedProjectURL(home: URL) -> URL {
        home.appendingPathComponent(".gemini/antigravity-cli/cache/default_project_id.txt")
    }

    private static func readCachedProjectID(home: URL) -> String? {
        let raw = try? String(contentsOf: cachedProjectURL(home: home), encoding: .utf8)
        let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return id.isEmpty || id == "default-cli-project" ? nil : id
    }

    private static func writeCachedProjectID(_ id: String, home: URL) {
        let url = cachedProjectURL(home: home)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? id.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func quotaInfos(from info: [String: Any]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func append(_ raw: Any?) {
            if let dict = raw as? [String: Any] { out.append(dict) }
            if let arr = raw as? [Any] {
                for item in arr {
                    if let dict = item as? [String: Any] { out.append(dict) }
                }
            }
        }
        append(info["quotaInfo"])
        append(info["quotaInfos"])
        append(info["dailyQuotaInfo"])
        append(info["dailyQuotaInfos"])
        append(info["weeklyQuotaInfo"])
        append(info["weeklyQuotaInfos"])
        return out
    }

    /// proto3 JSON omits zero values: a quota with a reset time but no
    /// fraction is spent — the one model that matters most.
    private static func remainingFraction(_ quota: [String: Any]) -> Double? {
        if let n = quota["remainingFraction"] as? Double { return n }
        if let n = quota["remainingFraction"] as? Int { return Double(n) }
        return quota["resetTime"] != nil ? 0 : nil
    }

    private static func windowKind(_ quota: [String: Any]) -> UsageWindowKind {
        let source = [
            quota["windowId"] as? String,
            quota["windowLabel"] as? String,
        ]
        .compactMap { $0 }
        .joined(separator: " ")
        .lowercased()
        if source.contains("week") || source.contains("7d") { return .weekly }
        if source.contains("month") { return .monthly }
        // Daily or unlabeled windows are not 5h: a "5h" label and 5h burn
        // pace were wrong for them. `.unknown` has no domain kind to lie with.
        return .unknown
    }

    private static func parseResetTime(_ raw: Any?) -> Date? {
        if let s = raw as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            return iso.date(from: s) ?? plain.date(from: s)
        }
        return nil
    }

    static func shortModelLabel(_ modelId: String) -> String {
        let trimmed = modelId.replacingOccurrences(of: "gemini-", with: "", options: .caseInsensitive)
        return trimmed.isEmpty ? modelId : trimmed
    }

    private struct OAuthClient: Sendable {
        let id: String
        let secret: String
    }

    private struct BinaryOAuth: Sendable {
        let ids: [String]
        let secrets: [String]
    }

    private struct OAuthCache: Sendable {
        /// The pair Google last accepted.
        var working: OAuthClient?
        /// Everything embedded in the `agy` binary (read once).
        var binary: BinaryOAuth?
    }

    /// Parallel polls refresh from several accounts at once: keep it locked.
    private static let oauthCache = OSAllocatedUnfairLock(initialState: OAuthCache())

    /// Installed-app OAuth clients embedded in `agy`. The binary has more than
    /// one googleusercontent id; the first hit is often the wrong one.
    private static func loadBinaryOAuth() -> BinaryOAuth {
        if let cached = oauthCache.withLock({ $0.binary }) { return cached }
        // This executable can be hundreds of MB. Let the OS reclaim clean
        // file-backed pages instead of allocating a private copy at startup.
        guard let path = locateAgyBinary(),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        else { return BinaryOAuth(ids: [], secrets: []) }
        let loaded = BinaryOAuth(
            ids: Array(scanEmbeddedClientIDs(data).reversed()),
            secrets: scanEmbeddedClientSecrets(data)
        )
        oauthCache.withLock { $0.binary = loaded }
        return loaded
    }

    /// Google installed-app IDs are `{digits}-{slug}.apps.googleusercontent.com`.
    /// Walking back through letters ate a preceding `it` (`it1071006060591-…`)
    /// so HTTP refresh used a client that does not exist.
    static func scanEmbeddedClientIDs(_ data: Data) -> [String] {
        let marker = Data(".apps.googleusercontent.com".utf8)
        var ids: [String] = []
        var search = data.startIndex
        while search < data.endIndex,
              let range = data[search...].range(of: marker)
        {
            var start = range.lowerBound
            while start > data.startIndex {
                let b = data[data.index(before: start)]
                let ok = (b >= 48 && b <= 57) || (b >= 97 && b <= 122) || b == 45
                if !ok { break }
                start = data.index(before: start)
            }
            if var id = String(data: data[start..<range.upperBound], encoding: .ascii) {
                while let first = id.first, !first.isNumber {
                    id.removeFirst()
                }
                if id.first?.isNumber == true,
                   id.contains("-"),
                   id.hasSuffix(".apps.googleusercontent.com"),
                   !ids.contains(id)
                {
                    ids.append(id)
                }
            }
            search = range.upperBound
        }
        return ids
    }

    /// Secrets are packed back-to-back in Go string tables without NUL terminators.
    /// Google OAuth `GOCSPX-` secrets are 35 characters (`GOCSPX-` + 28); include
    /// that exact length first so trailing packed symbols do not corrupt them.
    static func scanEmbeddedClientSecrets(_ data: Data) -> [String] {
        let marker = Data("GOCSPX-".utf8)
        let http = Data("http".utf8)
        let standardLength = 35
        var secrets: [String] = []
        var search = data.startIndex
        while search < data.endIndex, let range = data[search...].range(of: marker) {
            let bodyStart = range.upperBound
            var bodyEnd = data.index(bodyStart, offsetBy: 40, limitedBy: data.endIndex) ?? data.endIndex
            if let next = data[bodyStart...].range(of: marker) {
                bodyEnd = min(bodyEnd, next.lowerBound)
            }
            if let ht = data[bodyStart...].range(of: http) {
                bodyEnd = min(bodyEnd, ht.lowerBound)
            }
            var end = bodyStart
            while end < bodyEnd {
                let b = data[end]
                let ok = (b >= 48 && b <= 57) || (b >= 65 && b <= 90)
                    || (b >= 97 && b <= 122) || b == 45 || b == 95
                if !ok { break }
                end = data.index(after: end)
            }
            if let s = String(data: data[range.lowerBound..<end], encoding: .ascii),
               s.count >= 20, s.count <= 50
            {
                if s.count > standardLength {
                    let trimmed = String(s.prefix(standardLength))
                    if !secrets.contains(trimmed) { secrets.append(trimmed) }
                }
                if !secrets.contains(s) { secrets.append(s) }
            }
            search = range.upperBound
        }
        return secrets
    }

    static func locateAgyBinary() -> String? {
        let env = ProcessInfo.processInfo.environment
        if let override = env["AGY_BIN"], !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override)
        {
            return override
        }
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        if let hit = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return hit
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        task.arguments = ["agy"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let path = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func retryAfterDate(from http: HTTPURLResponse) -> Date? {
        guard let raw = http.value(forHTTPHeaderField: "Retry-After"),
              let seconds = TimeInterval(raw)
        else { return nil }
        return Date().addingTimeInterval(seconds)
    }

    private static func errorSnapshot(_ error: UsageError, fetchedAt: Date) -> UsageSnapshot {
        UsageSnapshot(
            primary: WindowUsage(usedFraction: 0, kind: .unknown),
            plan: nil,
            fetchedAt: fetchedAt,
            error: error
        )
    }
}
