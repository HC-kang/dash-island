import Foundation
import Combine
import UserNotifications

@MainActor
final class DashboardStore: ObservableObject {
    static let shared = DashboardStore(url: CredentialStore.appSupportURL.deletingLastPathComponent()
        .appendingPathComponent("DashIslandDashboard/groups.json"))
    @Published private(set) var book = DashboardBook()
    @Published var focus: UUID?
    @Published private(set) var readError = false
    private let url: URL
    private var hadFile = false

    init(url: URL) {
        self.url = url
        reload()
    }

    func reload() {
        guard FileManager.default.fileExists(atPath: url.path) else {
            if hadFile && !readError { readError = true }
            return
        }
        hadFile = true
        do {
            let value = try JSONDecoder().decode(DashboardBook.self, from: Data(contentsOf: url))
            guard Set(value.folders.map(\.id)).count == value.folders.count else { throw CocoaError(.fileReadCorruptFile) }
            if value != book { book = value }
            if let focus, !value.folders.contains(where: { $0.id == focus }) { self.focus = nil }
            if readError { readError = false }
        } catch { readError = true }
    }

    func save(_ draft: DashboardBook, replacing original: DashboardBook) throws {
        reload()
        guard !readError, book == original else { throw CocoaError(.fileWriteFileExists) }
        let root = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(draft)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        hadFile = true
        book = draft
        if let focus, !draft.folders.contains(where: { $0.id == focus }) { self.focus = nil }
    }
}

/// Public, third-party signal only. No account selectors, credentials or cookies.
@MainActor
final class GlobalResetFeed: ObservableObject {
    static let shared = GlobalResetFeed()
    static let url = URL(string: "https://codex-reset.com/")!
    private let preference = "watchCodexGlobalResets"
    private let cache = "lastCodexGlobalReset"
    @Published private(set) var enabled = false
    @Published private(set) var latest: Date?
    @Published private(set) var checked: Date?
    @Published private(set) var failed = false
    @Published private(set) var denied = false
    private var poller: Task<Void,Never>?

    func start() {
        latest = UserDefaults.standard.object(forKey: cache) as? Date
        if UserDefaults.standard.bool(forKey: preference) { set(true) }
    }

    #if ISLAND_SPLIT
    func mirror(_ active: Bool, latest: Date?, checked: Date?, failed: Bool, denied: Bool) {
        enabled = active
        self.latest = latest
        self.checked = checked
        self.failed = failed
        self.denied = denied
    }
    #endif

    func set(_ value: Bool) {
        #if ISLAND_SPLIT
        if DashboardSessionHost.isView {
            DashboardSessionHost.shared.toggleFeed(value)
            return
        }
        #endif
        enabled = value
        UserDefaults.standard.set(value, forKey: preference)
        poller?.cancel()
        failed = false
        guard value else { return }
        poller = Task {
            let center = UNUserNotificationCenter.current()
            denied = (try? await center.requestAuthorization(options: [.alert, .sound])) != true
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 12
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            while !Task.isCancelled {
                do {
                    let (data, response) = try await session.data(from: Self.url)
                    guard !Task.isCancelled else { return }
                    guard (response as? HTTPURLResponse)?.statusCode == 200,
                          response.url == Self.url,
                          let date = Self.parse(data, now: Date()), date >= (latest ?? .distantPast)
                    else { throw URLError(.cannotParseResponse) }
                    let changed = latest.map { date > $0 } ?? false
                    latest = date
                    checked = Date()
                    failed = false
                    UserDefaults.standard.set(date, forKey: cache)
                    if changed && !denied {
                        let content = UNMutableNotificationContent()
                        content.title = "Dash Island"
                        content.body = String(localized: "Codex Reset reported a global reset. Check your own limits.")
                        content.sound = .default
                        content.userInfo = ["globalReset": true]
                        try await center.add(UNNotificationRequest(identifier: "global-reset", content: content, trigger: nil))
                    }
                } catch { if !Task.isCancelled { failed = true } }
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
            }
        }
    }

    nonisolated static func parse(_ data: Data, now: Date) -> Date? {
        guard data.count <= 1_000_000, let html = String(data: data, encoding: .utf8),
              let tag = html.range(of: #"<time\s+id="reset-since-abs"\s+datetime="[^"]+""#, options: .regularExpression),
              let stamp = html[tag].split(separator: "\"").last else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        guard let date = formatter.date(from: String(stamp)) ?? ISO8601DateFormatter().date(from: String(stamp)),
              date <= now, date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }
}
