import Foundation

/// `status.json` for scripts (sketchybar, tmux, Raycast): an allowlisted
/// snapshot of what the island shows. Never holds tokens or file paths.
struct StatusExport: Codable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        var label: String
        var usedPercent: Int
        var resetAt: Date?
        var cached: Bool? = nil
        var limit: Int64? = nil
        var blocked: Bool? = nil

        /// Measured, not blocked, and its reset is still ahead of `date`.
        func usable(at date: Date) -> Bool {
            cached != true && blocked != true && (resetAt ?? .distantPast) > date
        }
    }

    struct Account: Codable, Equatable, Sendable, Identifiable {
        /// `UUID.short`.
        var id: String
        var label: String
        var vendor: String
        /// ok / warn / error.
        var health: String
        var windows: [Window]
        var lastSuccessAt: Date?
        var stale: Bool
        var plan: String? = nil
        var passes: [ResetPass]? = nil
        var burn: Double? = nil
        var recentCallAt: Date? = nil
        var lastIncreaseAt: Date? = nil
        var claudeWeeklyOnly: Bool? = nil
        var codexWeeklyOnly: Bool? = nil
        var accessDenied: Bool? = nil
        var uniqueLogin: Bool? = nil
        // Local log activity alone does not prove which login handled a call.
        var verifiedCallAt: Date? = nil
    }

    var version = 1
    var generatedAt: Date
    var accounts: [Account]

    static func encode(_ export: StatusExport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(export)
    }

    static func make(widgets: [WidgetViewModel], now: Date) -> StatusExport {
        StatusExport(generatedAt: now, accounts: widgets.map { w in
            let snapshot = w.identityMismatch ? nil : w.usageSnapshot
            let windows = snapshot?.allWindows.filter(\.isReported) ?? []
            return Account(
                id: w.id.short,
                label: w.title,
                vendor: w.vendorID,
                // Machine field: fixed English values, never the localized label.
                health: w.health == .ok ? "ok" : w.health == .warn ? "warn" : "error",
                windows: windows.map { Window(label: $0.displayLabel, usedPercent: IslandGlance.percent($0.usedFraction), resetAt: $0.resetAt, cached: $0.cached, limit: $0.limitTokens, blocked: $0.accessBlocked) },
                lastSuccessAt: w.lastSuccessAt,
                stale: w.readingIssue(at: now) != nil || snapshot?.monthlyLookupFailed == true || snapshot?.ordinaryUsageAllowed == false,
                plan: Account.tier(snapshot?.plan),
                passes: snapshot?.resetPasses ?? snapshot?.resetCreditsAvailable.map(ResetPass.credits),
                burn: snapshot != nil && w.burnRatio.isFinite ? BurnMotion.clampedRatio(w.burnRatio) : nil,
                recentCallAt: snapshot == nil ? nil : w.recentCallAt,
                lastIncreaseAt: snapshot == nil ? nil : w.lastIncreaseAt,
                claudeWeeklyOnly: w.vendorID == "claude" ? snapshot?.claudeWeeklyOnly : nil,
                codexWeeklyOnly: w.vendorID == "codex" ? snapshot?.codexWeeklyOnly : nil,
                accessDenied: snapshot?.ordinaryUsageAllowed == false ? true : nil,
                uniqueLogin: w.uniqueLogin,
                verifiedCallAt: snapshot != nil && w.uniqueLogin == true ? w.verifiedCallAt : nil
            )
        })
    }
}
