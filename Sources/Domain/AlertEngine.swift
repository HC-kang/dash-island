import Foundation

/// What we remember per (account, window) so an alert fires once per crossing.
/// `level`: 0 normal, 1 warning (80%), 2 critical (95%), 3 exhausted; for sign-in, 1 = broken.
struct AlertMemory: Codable, Equatable, Sendable {
    var level: Int
    var resetAt: Date?
}

enum UsageAlert: Equatable, Sendable {
    case crossed(account: String, window: String, percent: Int, critical: Bool)
    case recovered(account: String, window: String)
    case signIn(account: String)
    case planning(service: String, message: String)

    var kind: String {
        switch self {
        case .crossed(_, _, _, let critical): return critical ? "critical" : "warning"
        case .recovered: return "recovered"
        case .signIn: return "signIn"
        case .planning: return "planning"
        }
    }

    var title: String {
        switch self {
        case .crossed(let a, let w, let p, _): return String(localized: "\(a): \(w) at \(p)%")
        case .recovered(let a, let w): return String(localized: "\(a): \(w) limit reset")
        case .planning(let service, _): return service
        case .signIn(let a): return String(localized: "\(a) needs sign-in")
        }
    }

    var body: String {
        switch self {
        case .crossed(_, _, let percent, let critical):
            if percent >= 100 { return String(localized: "Limit reached. Requests are refused until the window resets.") }
            return critical ? String(localized: "Almost out. Requests may be refused until the window resets.") : String(localized: "Usage passed 80% of this window.")
        case .recovered: return String(localized: "The window reset. Usage is back below 80%.")
        case .planning(_, let message): return message
        case .signIn: return String(localized: "Open Dash Island and choose Sign in again.")
        }
    }
}

/// Pure alert policy. First reading only records; a level rise within one reset
/// window alerts once; a reset after a warning sends one recovery.
enum AlertEngine {
    static func level(_ used: Double) -> Int {
        used >= 1 ? 3 : used >= IslandGlance.criticalAt ? 2 : used >= IslandGlance.warnAt ? 1 : 0
    }

    static func usage(account: String, window: String, used: Double, resetAt: Date?,
                      memory: AlertMemory?) -> (UsageAlert?, AlertMemory) {
        let now = level(used)
        guard let memory else { return (nil, AlertMemory(level: now, resetAt: resetAt)) }
        if let old = memory.resetAt, let new = resetAt, abs(new.timeIntervalSince(old)) > 60 {
            let alert: UsageAlert? = memory.level >= 1 && now == 0 ? .recovered(account: account, window: window) : nil
            return (alert, AlertMemory(level: now, resetAt: resetAt))
        }
        // An on-demand reset can leave the scheduled boundary unchanged.
        // Ignore small dips and only re-arm on a return to near zero.
        if memory.level >= 1, used <= 0.05, used >= 0, memory.resetAt == resetAt {
            return (.recovered(account: account, window: window), AlertMemory(level: 0, resetAt: resetAt))
        }
        guard now > memory.level else { return (nil, memory) }  // keep the max within a window
        let alert = UsageAlert.crossed(account: account, window: window,
                                       percent: IslandGlance.percent(used), critical: now >= 2)
        return (alert, AlertMemory(level: now, resetAt: resetAt ?? memory.resetAt))
    }

    static func signIn(account: String, needsSignIn: Bool, memory: AlertMemory?) -> (UsageAlert?, AlertMemory) {
        let now = AlertMemory(level: needsSignIn ? 1 : 0, resetAt: nil)
        guard let memory else { return (nil, now) }
        return (needsSignIn && memory.level == 0 ? .signIn(account: account) : nil, now)
    }
}
