import Foundation

/// Tokens of one managed login, whatever file format the vendor uses.
protocol VendorSession {
    var accessToken: String { get }
    var refreshToken: String? { get }
}

extension ClaudeAdapter.ClaudeCreds: VendorSession {}
extension CodexAdapter.CodexCreds: VendorSession {}
extension GrokAdapter.GrokSession: VendorSession {}
extension AgyAdapter.AgyCreds: VendorSession {}

/// What one usage read says about a login that just finished.
enum UsageSmokeDecision: Equatable {
    case pass
    /// 401/403: this token cannot read usage.
    case reject
    /// 429, network or parse: says nothing about the login, so keep it.
    case softKeep
}

extension VendorAdapter {
    static func usageSmokeDecision(_ snapshot: UsageSnapshot) -> UsageSmokeDecision {
        switch snapshot.error {
        case nil: return .pass
        case .authRequired: return .reject
        case .rateLimited, .network, .parse, .unavailable: return .softKeep
        }
    }

    /// The first of `files` that holds a session. It remembers its file, so a
    /// refresh writes back to the same place.
    static func firstSession<Session>(
        in files: [URL], parse: (Data) -> Session?, file: WritableKeyPath<Session, URL?>
    ) -> Session? {
        for url in files {
            guard let data = try? Data(contentsOf: url), var session = parse(data) else { continue }
            session[keyPath: file] = url
            return session
        }
        return nil
    }

    /// Reauth must mint a *new session*. Leftover CLI sessions often rotate
    /// `accessToken` while keeping the same `refreshToken` (H1).
    /// Without a prior session (add), any non-empty one counts.
    static func isAcceptableLogin(
        _ session: some VendorSession,
        priorAccessToken: String?,
        priorRefreshToken: String? = nil
    ) -> Bool {
        guard !session.accessToken.isEmpty, session.accessToken != priorAccessToken else { return false }
        guard let priorRefreshToken, !priorRefreshToken.isEmpty else { return true }
        return session.refreshToken != priorRefreshToken
    }

    /// Make a managed folder, sign in, and leave nothing behind when that fails.
    /// `signIn` gets the folder and a short id, and returns the account's label.
    func addAccount(
        discard: (URL) -> Void = { _ in },
        signIn: (_ folder: URL, _ short: String) async throws -> String
    ) async throws -> AddAccountResult {
        let ref = UUID().uuidString
        do {
            let folder = try CredentialStore.createDirectory(for: ref)
            do {
                let label = try await signIn(folder, ref.short)
                return AddAccountResult(vendorID: id, label: label, credentialRef: ref)
            } catch {
                discard(folder)
                throw error
            }
        } catch {
            try? CredentialStore.removeDirectory(for: ref)
            throw error
        }
    }

    /// Sign in again with the session files moved aside, never deleted: Cancel
    /// or a failed login used to leave a healthy account with no refresh token.
    func replaceSession(files: [URL], signIn: () async throws -> Void) async throws {
        let prior = CredentialStore.PriorFiles.stash(files)
        do {
            try await signIn()
            prior.discard()
        } catch {
            prior.restore()
            throw VendorLoginError.reauth(error)
        }
    }
}
