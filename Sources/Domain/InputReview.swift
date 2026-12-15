import Foundation

/// One stream per login, session and model. No prompt text or event IDs.
/// Windows count backwards from the report cutoff so the newest two match
/// RecentWork. A selected chart interval has its own start and cutoff.
struct InputReview: Sendable {
    static let span: TimeInterval = 900
    private let completedOnly: Bool
    init(completedOnly: Bool = false) { self.completedOnly = completedOnly }

    // Historical reports must not repartition old calls whenever the view
    // refreshes. Use half-open UTC quarters. The live card remains rolling.
    private func cutoff(_ date: Date) -> Date {
        guard completedOnly else { return date }
        return Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / Self.span) * Self.span)
    }
    struct Key: Hashable, Sendable {
        let session: SessionUsage.Key
        let model: String
        let offset: Int
    }
    struct Window: Sendable {
        var all = UsageComposition()
        var large = UsageComposition()
        var first = Date.distantFuture, last = Date.distantPast
        var firstLarge = Date.distantFuture, lastLarge = Date.distantPast
        mutating func add(_ event: LocalUsageEvent, _ cost: Double?) {
            let t = event.tokens
            first = min(first, event.date)
            last = max(last, event.date)
            all.record(t, cost: cost)
            guard t.total - t.output >= 64_000, t.output <= 512 else { return }
            firstLarge = min(firstLarge, event.date)
            lastLarge = max(lastLarge, event.date)
            large.record(t, cost: cost)
        }
        var repeated: Bool {
            large.records >= 6 && large.records * 5 >= all.records * 3 &&
                lastLarge.timeIntervalSince(firstLarge) >= 120
        }
        var supported: Bool { all.records >= 6 && last.timeIntervalSince(first) >= 120 }
        var perCall: Double { Double(all.tokens.total) / Double(max(1, all.records)) }
        var unitCost: Double? {
            guard !all.amount.unpriced, let usd = all.amount.usd, usd.isFinite, all.records > 0 else { return nil }
            return usd / Double(all.records)
        }
    }
    struct Finding: Identifiable, Sendable {
        let id: Key
        let end: Date
        let window: Window
        let next: Window?
        var input: Int64 { window.large.tokens.total - window.large.tokens.output }
        var cached: Int64 { window.large.tokens.cacheRead }
        var tokenChange: Double? {
            guard let next, window.perCall > 0 else { return nil }
            return next.perCall / window.perCall - 1
        }
        var costChange: Double? {
            guard let a = window.unitCost, let b = next?.unitCost, a > 0 else { return nil }
            let change = b / a - 1
            return change.isFinite ? change : nil
        }
    }
    private struct Gap: Hashable, Sendable {
        let member: String
        let offset: Int
    }
    private var windows = [Key: Window]()
    private var gaps = Set<Gap>()
    private(set) var limited = false
    private(set) var findings = [Finding]()

    mutating func record(_ session: SessionUsage.Key?, member: String, event: LocalUsageEvent,
                         cost: Double?, start: Date, end: Date) {
        guard !limited, start <= event.date, event.date <= end, end.timeIntervalSince(start) <= 31 * 86400 else { return }
        let end = cutoff(end)
        if completedOnly && event.date >= end { return }
        let age = end.timeIntervalSince(event.date)
        let offset = max(0, Int(ceil(age / Self.span)) - 1)
        guard end.addingTimeInterval(-Double(offset + 1) * Self.span) >= start else { return }
        guard let session, !event.model.isEmpty, event.model.utf8.count <= 160 else {
            gaps.insert(Gap(member: member, offset: offset))
            if gaps.count >= 8192 { limited = true }
            return
        }
        let key = Key(session: session, model: event.model, offset: offset)
        guard windows.count < 8192 || windows[key] != nil else { limited = true; return }
        windows[key, default: Window()].add(event, cost)
    }

    mutating func finish(end: Date, incomplete: Set<String>) {
        defer { windows.removeAll(); gaps.removeAll() }
        guard !limited else { return }
        func missing(_ key: Key) -> Bool {
            gaps.contains(Gap(member: key.session.member, offset: key.offset))
        }
        let end = cutoff(end)
        var found = [Finding]()
        for (key, window) in windows where window.repeated {
            guard !incomplete.contains(key.session.member), !missing(key) else { continue }
            let later = Key(session: key.session, model: key.model, offset: key.offset - 1)
            let next = windows[later].flatMap { $0.supported && !missing(later) ? $0 : nil }
            found.append(Finding(id: key, end: end.addingTimeInterval(-Double(key.offset) * Self.span),
                                 window: window, next: next))
        }
        findings = found.sorted {
            if $0.input != $1.input { return $0.input > $1.input }
            if $0.end != $1.end { return $0.end > $1.end }
            return ($0.id.session.ref.session, $0.id.session.member, $0.id.model) <
                   ($1.id.session.ref.session, $1.id.session.member, $1.id.model)
        }
    }
}

extension InputReview {
    /// Each line is a comparison, not a ledger. Consecutive findings may
    /// share a window. Keep account names, provider IDs and models out.
    func csv(projects: [SessionUsage.Project], example: Bool, partial: Bool) -> Data {
        let lookup = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var output = "\u{feff}source,partial,project,session_number,stream_number,start_utc,end_utc,large_calls,large_input,cache_read,large_output,calls,total_tokens,tokens_per_call,api_equivalent_usd_per_call,next_end_utc,next_calls,next_total_tokens,next_tokens_per_call,next_api_equivalent_usd_per_call,tokens_change_ratio,api_change_ratio\r\n"
        var streams = [SessionUsage.Key: [String: Int]]()
        func decimal(_ value: Double?) -> String { value.map { String($0) } ?? "" }
        for f in findings {
            let key = f.id.session
            guard let project = lookup[key.ref.directory], let number = project.numbers[key] else { continue }
            let index = streams[key]?[f.id.model] ?? ((streams[key]?.count ?? 0) + 1)
            streams[key, default: [:]][f.id.model] = index
            let a = f.window
            var cells = [example ? "example" : "local", String(partial), UsageAnalysis.csvField(project.name),
                         String(number), String(index), f.end.addingTimeInterval(-Self.span).ISO8601Format(), f.end.ISO8601Format()]
            cells += [String(a.large.records), String(f.input), String(f.cached), String(a.large.tokens.output),
                      String(a.all.records), String(a.all.amount.tokens), decimal(a.perCall), decimal(a.unitCost)]
            if let b = f.next {
                cells += [f.end.addingTimeInterval(Self.span).ISO8601Format(), String(b.all.records),
                          String(b.all.amount.tokens), decimal(b.perCall), decimal(b.unitCost),
                          decimal(f.tokenChange), decimal(f.costChange)]
            } else { cells += Array(repeating: "", count: 7) }
            output += cells.joined(separator: ",") + "\r\n"
        }
        return Data(output.utf8)
    }
}
