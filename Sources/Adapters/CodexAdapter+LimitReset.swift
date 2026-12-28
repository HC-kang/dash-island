import Foundation

/// Codex reset credits. Contract from openai/codex `backend-client`
/// (`rate_limit_resets.rs`) and the Codex TUI `/usage` flow.
extension CodexAdapter: LimitResetting {
    static let resetCreditsURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!
    static let resetConsumeURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume")!

    func limitResetOffer(_ ref: CredentialRef) async -> Result<LimitResetOffer, LimitResetFailure> {
        guard let creds = Self.readCredentials(codexHome: CredentialStore.directoryURL(for: ref)) else {
            return .failure(.unavailable)
        }
        var req = Self.accountRequest(url: Self.resetCreditsURL, token: creds.accessToken, accountID: creds.accountID)
        req.timeoutInterval = 10
        return await Self.limitResetCall(req) {
            Self.parseResetCredits($0).map { LimitResetOffer(available: $0) }
        }
    }

    func useLimitReset(
        _ ref: CredentialRef,
        offer: LimitResetOffer,
        requestID: String
    ) async -> Result<LimitResetResult, LimitResetFailure> {
        guard let creds = Self.readCredentials(codexHome: CredentialStore.directoryURL(for: ref)) else {
            return .failure(.unavailable)
        }
        let req = Self.resetConsumeRequest(token: creds.accessToken, accountID: creds.accountID, requestID: requestID)
        return await Self.limitResetCall(req, parse: Self.parseResetConsume)
    }

    /// `POST …/consume` with `{"redeem_request_id": id}`. No `credit_id`: the
    /// backend spends the next available credit.
    static func resetConsumeRequest(token: String, accountID: String?, requestID: String) -> URLRequest {
        var req = accountRequest(url: resetConsumeURL, token: token, accountID: accountID)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["redeem_request_id": requestID])
        req.timeoutInterval = 15
        return req
    }

    /// `{"code": "reset" | "nothing_to_reset" | "no_credit" | "already_redeemed", …}`.
    /// An unknown code is nil: the caller treats the outcome as unknown.
    static func parseResetConsume(_ data: Data) -> LimitResetResult? {
        guard let code = data.jsonObject?["code"] as? String else { return nil }
        switch code {
        case "reset": return .reset(left: nil)
        case "already_redeemed": return .alreadyDone
        case "nothing_to_reset": return .notLimited
        case "no_credit": return .noCredit
        default: return nil
        }
    }
}
