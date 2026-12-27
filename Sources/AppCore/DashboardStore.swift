import Foundation
import Combine
import UserNotifications

@MainActor
final class DashboardStore: ObservableObject {
    /// Every build reads and writes the same groups.
    static var fileURL: URL { CredentialStore.supportRootURL.appendingPathComponent("DashIslandDashboard/groups.json") }
    static let shared = DashboardStore(url: fileURL)
    @Published private(set) var book = DashboardBook()
    @Published var focus: UUID?
    @Published private(set) var readError = false
    /// The last good groups, or none while the file cannot be read.
    var readableBook: DashboardBook { readError ? DashboardBook() : book }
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
            dropMissingFocus()
            if readError { readError = false }
        } catch { readError = true }
    }

    func save(_ draft: DashboardBook, replacing original: DashboardBook) throws {
        reload()
        guard !readError, book == original else { throw CocoaError(.fileWriteFileExists) }
        try CredentialStore.createOwnerOnlyFolder(url.deletingLastPathComponent())
        try CredentialStore.writeOwnerOnly(JSONEncoder().encode(draft), to: url)
        hadFile = true
        book = draft
        dropMissingFocus()
    }

    private func dropMissingFocus() {
        if let focus, book.folder(focus) == nil { self.focus = nil }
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
            denied = (try? await LocalNotice.authorize()) != true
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
                        try await UNUserNotificationCenter.current().add(LocalNotice.request(
                            "global-reset",
                            body: String(localized: "Codex Reset reported a global reset. Check your own limits."),
                            sound: true, info: [LocalNotice.Key.globalReset: true]))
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
        guard let date = JSONDate().iso(String(stamp)), date <= now, date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }
}
