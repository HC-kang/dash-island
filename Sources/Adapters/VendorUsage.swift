import Foundation

// Reading usage: the HTTP rules and the window shape every adapter shares.
// One copy, so a fix reaches all vendors at once.

extension VendorAdapter {
    static func errorSnapshot(_ error: UsageError, fetchedAt: Date) -> UsageSnapshot {
        UsageSnapshot(failed: error, fetchedAt: fetchedAt)
    }

    /// One usage GET: the body of a 200, or what any other answer means for the account.
    static func usageBody(_ request: URLRequest) async -> Result<Data, UsageError> {
        var request = request
        // Default is 60s; a stalled host held a poll slot that long.
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(.network("bad response"))
            }
            switch http.statusCode {
            case 200:
                return .success(data)
            case 401, 403:
                // Expired, revoked, or a scope is missing: the login has to change.
                return .failure(.authRequired)
            case 429:
                return .failure(.rateLimited(retryAfter: http.retryAfterDate))
            default:
                return .failure(.network("HTTP \(http.statusCode)"))
            }
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }
}

extension LimitResetting {
    /// One reset call: the parsed answer, or why there is no definite one.
    static func limitResetCall<Answer>(
        _ request: URLRequest,
        parse: (Data) -> Answer?
    ) async -> Result<Answer, LimitResetFailure> {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse
        else { return .failure(.network) }
        if let failure = LimitResetFailure.from(status: http.statusCode) { return .failure(failure) }
        guard let answer = parse(data) else { return .failure(.parse) }
        return .success(answer)
    }
}

extension HTTPURLResponse {
    /// `Retry-After` in seconds from now. These vendors do not send the date form.
    var retryAfterDate: Date? {
        guard let raw = value(forHTTPHeaderField: "Retry-After"), let seconds = TimeInterval(raw)
        else { return nil }
        return Date().addingTimeInterval(seconds)
    }
}

extension WindowUsage {
    /// One quota window from vendor JSON, nil when it carries no reading.
    /// Token counters win over `percent`: they move in finer steps than whole
    /// percents. `percent` is always [0, 100] (0.5 = half a percent, not 50%).
    init?(json: [String: Any], percent: Double?, resetAt: Date?, kind: UsageWindowKind) {
        func counter(_ keys: String...) -> Int64? {
            keys.lazy.compactMap { JSONNumber.int64(json[$0]) }.first
        }
        let used = counter("used_tokens", "tokens_used", "used")
        let limit = counter("limit_tokens", "tokens_limit", "limit")
        let fraction: Double
        if let used, let limit, limit > 0 {
            fraction = Double(used) / Double(limit)
        } else if let percent, percent.isFinite {
            fraction = percent / 100
        } else {
            return nil
        }
        self.init(
            usedFraction: min(1, max(0, fraction)),
            resetAt: resetAt,
            usedTokens: used,
            limitTokens: limit,
            kind: kind
        )
    }
}
