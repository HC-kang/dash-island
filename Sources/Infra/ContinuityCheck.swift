import Foundation

/// A completed call proves activity, not that the user avoided downtime.
/// Match the provider's session across two verified logins, never by folder.
struct ContinuityCheck: Sendable {
    let source, target: Account
    let issued, delivered, full, reset: Date

    var end: Date { min(reset, full.addingTimeInterval(600)) }

    func read(root: URL, now: Date) -> WarningReceipt.Continuation? {
        let provider = source.vendorID
        let start = issued.addingTimeInterval(-180)
        let tracking = root.appendingPathComponent("tracking")
        let db = tracking.appendingPathComponent("account-usage.sqlite")
        guard source.id != target.id, target.vendorID == provider, ["codex","claude"].contains(provider),
              issued <= delivered, delivered < full, full < reset, end <= now,
              db.standardizedFileURL.path == db.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
        func key(_ row: Account) -> Data? {
            let file = root.appendingPathComponent("accounts").appendingPathComponent(row.credentialRef).appendingPathComponent("usage-match")
            guard UUID(uuidString: row.credentialRef) != nil, (row.lastAuthenticatedAt ?? row.createdAt) <= start,
                  file.standardizedFileURL.path == file.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
            return DashboardActivity.currentMatch(file, for: row)
        }
        guard let a = key(source), let b = key(target) else { return nil }
        var owners = [String: Role]()
        var calls = [Call]()
        var invalid = false
        let notice = AccountUsageReader.scan(provider: provider, directory: tracking, start: start, now: end,
                                              includeID: true, includeSessions: true) { identity, event, digest in
            guard !invalid, event.date < reset, event.tokens.output > 0 else { return }
            if owners[identity] == nil {
                let from = DashboardActivity.match(source, identity) == a
                let to = DashboardActivity.match(target, identity) == b
                if (from && to) || owners.count >= 128 { invalid = true; return }
                owners[identity] = from ? .source : to ? .target : .other
            }
            guard let owner = owners[identity], owner != .other else { return }
            guard let session = OrcaSessionIndex.directSession(provider, event: event.id, digest: digest),
                  calls.count < 4096 else { invalid = true; return }
            calls.append(Call(role: owner, session: session, at: event.date, id: event.id))
        }
        guard !invalid, notice == nil, key(source) == a, key(target) == b else { return nil }
        return evaluate(calls)
    }

    enum Role { case source, target, other }
    struct Call {
        let role: Role
        let session: OrcaSessionIndex.SessionKey
        let at: Date
        let id: String
    }

    func evaluate(_ calls: [Call]) -> WarningReceipt.Continuation? {
        let active = calls.filter { $0.role == .source && (0..<180).contains(issued.timeIntervalSince($0.at)) }
        let sessions = Set(active.map(\.session))
        guard sessions.count == 1, let session = sessions.first else { return nil }
        let same = calls.filter { $0.session == session }
        let backup = same.filter { $0.role == .target }.sorted { $0.at < $1.at }
        guard let first = backup.first, first.at > delivered,
              !same.contains(where: { $0.role == .source && $0.at >= first.at }),
              Set(same.map(\.id)).count == same.count,
              backup.count >= 2, let last = backup.last, last.at > full, last.at <= end, last.at < reset,
              last.at > first.at else { return nil }
        return first.at < full ? .across : .after
    }
}
