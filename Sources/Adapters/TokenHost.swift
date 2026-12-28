import Foundation

/// What a refused OAuth token-endpoint call means for the account.
///
/// Shared by all four adapters. A busy token host is not a usage 429 (that fed
/// the 2h/4h streak) and not a dead login (that painted a red "reconnect").
/// Only a spent or revoked grant needs the user; everything else keeps the
/// session and retries (Claude learned this 2026-08-30/31).
enum TokenHostFailure: Equatable {
    /// The refresh grant is spent or revoked. Only a new sign-in helps.
    case rejected
    /// The client id / secret was refused. Another client may still work.
    case badClient
    /// 429, 5xx, network, or an answer we do not know. Keep the session.
    case unavailable(retryAt: Date?)

    /// Longest quiet one token-host `Retry-After` may impose (was 3h, then 15m).
    static let maxQuiet: TimeInterval = 15 * 60

    private static let grantMarkers = [
        "invalid_grant", "invalid_token",
        // OpenAI (Codex) refresh-token family errors.
        "refresh_token_expired", "refresh_token_reused", "refresh_token_invalidated",
    ]
    private static let clientMarkers = ["invalid_client", "unauthorized_client"]

    static func classify(
        status: Int,
        body: Data,
        retryAfter: String?,
        now: Date = Date()
    ) -> TokenHostFailure {
        if (400...403).contains(status) {
            let text = (String(data: body, encoding: .utf8) ?? "").lowercased()
            if grantMarkers.contains(where: text.contains) { return .rejected }
            if clientMarkers.contains(where: text.contains) { return .badClient }
        }
        if status == 429 {
            return .unavailable(retryAt: quietUntil(retryAfter: retryAfter, now: now))
        }
        return .unavailable(retryAt: nil)
    }

    /// `Retry-After` seconds, capped at `maxQuiet`; no header → `maxQuiet`.
    static func quietUntil(retryAfter: String?, now: Date = Date()) -> Date {
        let cap = now.addingTimeInterval(maxQuiet)
        guard let raw = retryAfter?.trimmingCharacters(in: .whitespaces),
              let seconds = TimeInterval(raw), seconds.isFinite, seconds >= 0
        else { return cap }
        return min(now.addingTimeInterval(seconds), cap)
    }

    /// Caption text for a soft failure. "token quiet" keeps rings and a yellow
    /// notice (`UsageSnapshotMerge`); it never demands a reconnect.
    static func quietMessage(status: Int?) -> String {
        switch status {
        case nil: return "token quiet — network error"
        case 429?: return "token quiet — oauth rate limited"
        case let code?: return "token quiet — token host HTTP \(code)"
        }
    }

    /// Poll result for a soft refresh failure: last-good rings stay and the
    /// orchestrator retries at `retryAt` (its own soft spacing when nil).
    static func quietSnapshot(message: String, retryAt: Date?, fetchedAt: Date) -> UsageSnapshot {
        UsageSnapshot(failed: .unavailable(message), fetchedAt: fetchedAt, retryAt: retryAt)
    }
}

/// What a refresh did to one managed session (Codex, Grok).
enum TokenRefreshOutcome<Session: Equatable>: Equatable {
    /// Refreshed, or still fresh enough that no POST was needed.
    case success(Session)
    /// No refresh token / unreadable file: nothing to refresh with.
    case skipped
    /// Spent or revoked grant: only a new CLI login helps.
    case rejected
    /// Token host busy / down (429, 5xx, network): keep the session.
    case unavailable(String, retryAt: Date?)
}

/// One POST to an OAuth token endpoint.
enum TokenHost {
    static let formType = "application/x-www-form-urlencoded"

    static func request(_ url: URL, body: Data?, contentType: String = formType) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 12
        req.httpBody = body
        return req
    }

    /// Form fields in the given order. RFC 3986 unreserved characters stay as they are.
    static func form(_ fields: KeyValuePairs<String, String>) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let pairs = fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    /// Refresh one session file: POST, merge the answer, write it back.
    /// `merge` returns the new file content and the session it holds. Call it
    /// with the folder's refresh lock held; the server rotates single-use tokens.
    static func refresh<Session>(
        _ request: URLRequest,
        vendor: VendorID,
        file: URL,
        merge: (_ answer: Data) -> (file: Data, session: Session)?
    ) async -> TokenRefreshOutcome<Session> {
        let answer: Data
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable(TokenHostFailure.quietMessage(status: nil), retryAt: nil)
            }
            guard (200..<300).contains(http.statusCode) else {
                switch TokenHostFailure.classify(
                    status: http.statusCode,
                    body: data,
                    retryAfter: http.value(forHTTPHeaderField: "Retry-After")
                ) {
                case .rejected, .badClient:
                    Log.auth.warn("refresh vendor=\(vendor) outcome=rejected http=\(http.statusCode)")
                    return .rejected
                case .unavailable(let retryAt):
                    Log.auth.warn("refresh vendor=\(vendor) outcome=quiet http=\(http.statusCode)")
                    return .unavailable(TokenHostFailure.quietMessage(status: http.statusCode), retryAt: retryAt)
                }
            }
            answer = data
        } catch {
            Log.auth.warn("refresh vendor=\(vendor) outcome=failed error=\(error.localizedDescription)")
            return .unavailable(TokenHostFailure.quietMessage(status: nil), retryAt: nil)
        }
        guard let next = merge(answer) else {
            return .unavailable("token quiet — token refresh parse failed", retryAt: nil)
        }
        do {
            try CredentialStore.writeSecret(next.file, to: file)
        } catch {
            // The server already rotated: the old refresh token is spent.
            Log.auth.error("refresh vendor=\(vendor) outcome=writeFailed error=\(error.localizedDescription)")
            return .unavailable("token quiet — credential write failed", retryAt: nil)
        }
        return .success(next.session)
    }
}
