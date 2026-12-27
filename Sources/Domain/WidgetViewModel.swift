import Foundation

/// One hover tooltip row: usage + optional reset countdown.
struct HoverWindowLine: Equatable, Sendable {
    /// Window kind label (`5h` / `wk` / `mo`).
    var label: String
    /// Usage text (`18%` or `28k / 150k`).
    var usage: String
    /// When this window resets; live-formatted in the tooltip.
    var resetAt: Date?

    func text(now: Date = Date()) -> String {
        guard let resetAt else { return "\(label)  \(usage)" }
        return "\(label)  \(usage)  ·  \(IslandGlance.resetText(resetAt, now: now))"
    }
}

/// Traffic-light health for the widget corner dot. Ordered from best to worst.
enum AccountHealth: Int, Comparable, Sendable {
    case ok
    case warn
    case error

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Short hover string (English, monospaced-friendly).
    var defaultLabel: String {
        switch self {
        case .ok: return String(localized: "ok")
        case .warn: return String(localized: "warning")
        case .error: return String(localized: "error")
        }
    }

    /// Derive from account poll state **and** vendor platform status page.
    static func resolve(
        error: UsageError?,
        notice: String?,
        awaitingFirst: Bool,
        service: VendorServiceSnapshot? = nil,
        authCaption: String? = nil
    ) -> (health: AccountHealth, tooltip: String) {
        var health: AccountHealth = .ok
        var parts: [String] = []

        // Platform (status.claude.com / status.openai.com / status.x.ai).
        if let service, service.level != .operational {
            health = service.level.accountHealth
            parts.append(service.summary)
        }

        // Account / credentials.
        if awaitingFirst {
            health = max(health, .warn)
            parts.append(String(localized: "waiting for first sample"))
        }
        if let error {
            switch error {
            case .authRequired:
                health = max(health, .error)
                parts.append(authCaption ?? String(localized: "needs sign-in"))
            case .rateLimited:
                health = max(health, .warn)
                parts.append(String(localized: "rate limited"))
            case .network(let m):
                health = max(health, .warn)
                parts.append(m.isEmpty ? String(localized: "network error") : m)
            case .parse(let m):
                health = max(health, .error)
                parts.append(m.isEmpty ? String(localized: "parse error") : m)
            case .unavailable(let m):
                health = max(health, .warn)
                parts.append(m.isEmpty ? String(localized: "unavailable") : m)
            }
        }
        if let notice, !notice.isEmpty {
            health = max(health, .warn)
            parts.append(notice)
        }

        if parts.isEmpty {
            if let service, service.level == .operational {
                return (.ok, service.summary)
            }
            return (.ok, String(localized: "ok"))
        }
        // Prefer a single readable line; join if both service + account speak.
        let tip = parts.joined(separator: " · ")
        return (health, tip)
    }
}

/// Vendor **platform** health from official status pages (not our account poll).
enum ServiceLevel: Int, Equatable, Comparable, Sendable {
    case unknown = -1
    case operational = 0
    case degraded = 1
    case outage = 2

    static func < (lhs: ServiceLevel, rhs: ServiceLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var accountHealth: AccountHealth {
        switch self {
        // Don't paint yellow solely for a failed status fetch.
        case .operational, .unknown: return .ok
        case .degraded: return .warn
        case .outage: return .error
        }
    }
}

struct VendorServiceSnapshot: Equatable, Sendable {
    var level: ServiceLevel
    /// Short line for tooltip, e.g. "Claude: All Systems Operational".
    var summary: String
    var fetchedAt: Date
    var sourceURL: String

    static func unknown(vendor: String, reason: String = String(localized: "status unavailable")) -> VendorServiceSnapshot {
        VendorServiceSnapshot(
            level: .unknown,
            summary: "\(vendor): \(reason)",
            fetchedAt: Date(),
            sourceURL: ""
        )
    }
}

/// Presentation-ready account widget state. Views render only this model.
struct WidgetViewModel: Identifiable, Equatable, Sendable {
    var usageSnapshot: UsageSnapshot? = nil
    var id: AccountID
    var title: String
    /// Vendor key for logo badge (`claude` / `codex` / `grok`).
    var vendorID: VendorID
    var tint: VendorTint
    /// Primary ring fraction after display-mode mapping (0...1).
    var primaryFraction: Double
    var secondaryFraction: Double?
    /// Optional third ring (Fable / Codex model limit / …).
    var tertiaryFraction: Double? = nil
    /// Raw used fraction 0...1 (never flipped by Remaining mode) — for hot chrome.
    var usedPrimaryFraction: Double
    var centerPercent: Int
    /// Raw burn ratio from `BurnRate` (not yet needle-mapped).
    var burnRatio: Double
    /// API Δ vs local session activity (hover honesty).
    var burnSource: BurnSignalSource = .none
    /// Session-scale EWMA (slower than needle). Hover honesty.
    var burnLongRatio: Double = 0
    /// Last usage sample that fed the needle.
    var burnSampleAt: Date? = nil
    /// Integer-% API (Claude/Codex) — needle has ±1% quant uncertainty.
    var burnQuantized: Bool = false
    /// Structured hover rows (usage + reset). Prefer over legacy `hoverLines`.
    var hoverWindows: [HoverWindowLine]
    /// Short under-widget caption (often truncated).
    var errorCaption: String?
    /// Full multi-line explanation for the downward hover tooltip.
    var detailCaption: String? = nil
    /// Soft notice (token expiring, etc.) — not a hard error.
    var noticeCaption: String? = nil
    /// Last vendor poll attempt (ok or fail) — for “checked Xm ago”.
    var lastCheckedAt: Date? = nil
    /// Last clean usage sample, if any.
    var lastSuccessAt: Date? = nil
    /// When the current 429/auth cooldown ends (auto-retry).
    var retryAt: Date? = nil
    /// No successful sample yet — show quiet loading skeleton instead of 0%.
    var isAwaitingFirstSample: Bool
    /// Corner status light.
    var health: AccountHealth = .ok
    /// Hover text for the status light.
    var healthTooltip: String = String(localized: "ok")
    /// Estimated primary ring end between API samples, after display-mode mapping.
    /// Drawn as a faint extension, never as the centre number — it is a hint built
    /// from locally captured calls, not a vendor reading. Nil when we cannot build
    /// one, which is the normal state right after a poll.
    var projectedPrimaryFraction: Double? = nil
    /// Credentials were rejected; the caption becomes a "Sign in ›" action.
    var needsReauth: Bool = false

    var workHistory = WorkHistory()
    var latestFailed = false
    var restoredReading = false
    var identityMismatch = false
    var staleAtBuild = false
    var recentCallAt: Date? = nil
    var verifiedCallAt: Date? = nil
    var uniqueLogin: Bool? = nil
    var lastIncreaseAt: Date? = nil

    /// Flat strings for accessibility / demos.
    var hoverLines: [String] {
        // Burn is the red needle only — no engineer debug lines for end users.
        hoverWindows.map { $0.text() } + [captionBody].compactMap { $0 }
    }

    /// The fullest explanation there is, for tips and accessibility.
    var captionBody: String? {
        [detailCaption, noticeCaption, errorCaption].compactMap { $0 }.first { !$0.isEmpty }
    }

    /// Whether the body hover card has anything to show.
    var hasHoverBody: Bool { !hoverWindows.isEmpty || captionBody != nil }

    /// Key of this account in the dashboard book and in exported rows.
    var dashboardID: String { DashboardBook.key(vendorID, id) }
}
