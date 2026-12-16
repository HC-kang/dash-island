import Foundation

/// Token totals describe the folder breakdown. The independent call counts
/// describe the collector and include only events with recorded output.
struct SessionCoverage: Sendable {
    typealias Bin = DashboardActivity.Bin
    enum Origin { case session, request, conflict, missing }
    enum Reason: CaseIterable {
        case noRequestMatch, noFolder, conflict, missing, limit, unsupported
    }

    struct Calls: Sendable {
        var total = 0
        var direct = 0
        var lastHour = 0
        var lastHourDirect = 0

        mutating func record(direct: Bool, recent: Bool) {
            total += 1
            if direct { self.direct += 1 }
            if recent {
                lastHour += 1
                if direct { lastHourDirect += 1 }
            }
        }
    }

    private(set) var services = [String: Calls]()
    private(set) var excluded = [Reason: Bin]()
    private(set) var recovered = Bin()

    static func tokenShare(linked: Int64, unlinked: Int64, locale: Locale = .ui) -> String? {
        let total = Double(linked) + Double(unlinked)
        guard total > 0 else { return nil }
        func percent(_ value: Double) -> String {
            value.formatted(.percent.precision(.fractionLength(0...1)).locale(locale))
        }
        let share = percent(Double(linked) / total)
        if unlinked > 0 && share == percent(1) { return ">" + percent(0.999) }
        if linked > 0 && share == percent(0) { return "<" + percent(0.001) }
        return share
    }

    mutating func record(provider: String, origin: Origin, event: LocalUsageEvent,
                         through end: Date, bin: Bin, matched: Bool, included: Bool) {
        if event.tokens.output > 0 {
            services[provider, default: Calls()].record(direct: origin == .session,
                                                       recent: (0...3600).contains(end.timeIntervalSince(event.date)))
        }
        if included {
            if origin == .request { recovered.merge(bin) }
            return
        }
        if matched { exclude(bin, for: .limit); return }
        switch origin {
        case .session: exclude(bin, for: .noFolder)
        case .request: exclude(bin, for: .noRequestMatch)
        case .conflict: exclude(bin, for: .conflict)
        case .missing: exclude(bin, for: .missing)
        }
    }

    mutating func exclude(_ bin: Bin, for reason: Reason) {
        guard bin.hasData else { return }
        excluded[reason, default: Bin()].merge(bin)
    }
}
