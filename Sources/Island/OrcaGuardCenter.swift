import AppKit
import Combine

/// A one-way launch hint from Orca and a separate display-only response.
/// No listener on a network port and no CLI polling loop.
@MainActor
final class OrcaGuardCenter: ObservableObject {
    static let shared = OrcaGuardCenter()
    private static let bundle = "com.stablyai.orca"
    private static let directory = CredentialStore.appSupportURL.appendingPathComponent("OrcaBridge")
    private var subscriptions = Set<AnyCancellable>()
    private var source: DispatchSourceFileSystemObject?
    private var requestID: UUID?
    private var focus = "all"
    private var lastCheck = Date.distantPast
    private var busy = false
    private var pending = false
    private var expiry: Task<Void, Never>?
    @Published private(set) var latest: OrcaPreflight?
    private var hadReading = false
    private var active = Set<AccountID>()
    private var session = DashboardSession()
    private var starts = [String: OrcaBrief]()
    private var lastWritten: OrcaBrief?
    @Published private(set) var risks = [ActiveQuotaRisk]()
    @Published private(set) var summary: OrcaBrief?

    private struct Request: Decodable {
        let nonce: UUID
        let agent: String
        let at: Double
    }

    private var running: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundle).isEmpty
    }

    func start() {
        guard source == nil else { return }
        let folder = Self.directory
        do {
            guard folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.standardizedFileURL.path else { return }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let attrs = try FileManager.default.attributesOfItem(atPath: folder.path)
            guard (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0 else { return }
        } catch { return }
        let descriptor = open(folder.path, O_EVTONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { return }
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        watch.setEventHandler { [weak self] in self?.receive() }
        watch.setCancelHandler { close(descriptor) }
        source = watch
        watch.resume()
        let nc = NSWorkspace.shared.notificationCenter
        nc.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: RunLoop.main).sink { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == Self.bundle { self?.check() }
            }.store(in: &subscriptions)
        nc.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .receive(on: RunLoop.main).sink { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == Self.bundle {
                    self?.latest = nil
                    self?.starts = [:]
                    self?.lastCheck = .distantPast
                    self?.render()
                }
            }.store(in: &subscriptions)
        UsageOrchestrator.shared.$widgets.throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.observe($0) }.store(in: &subscriptions)
        AccountStore.shared.$accounts.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.invalidate()
        }.store(in: &subscriptions)
        DashboardStore.shared.$book.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.invalidate()
        }.store(in: &subscriptions)
        receive(startup: true)
        if !busy && running { check() }
    }

    private func invalidate() {
        latest = nil
        starts.removeAll()
        risks.removeAll()
        render()
        if running { check(force: true) }
    }

    private func receive(startup: Bool = false) {
        let file = Self.directory.appendingPathComponent("request.json")
        guard file.resolvingSymlinksInPath().standardizedFileURL.path == file.standardizedFileURL.path,
              let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, (info.fileSize ?? 1025) <= 1024,
              let data = try? Data(contentsOf: file), let request = try? JSONDecoder().decode(Request.self, from: data),
              request.nonce != requestID, startup || (0...30).contains(Date().timeIntervalSince1970 - request.at / 1000),
              request.agent == "all" || OrcaPreflight.services.contains(request.agent) else { return }
        requestID = request.nonce
        starts.removeAll()
        latest = nil
        focus = request.agent
        render()
        check(force: true)
    }

    func currentRisk(_ id: AccountID) -> ActiveQuotaRisk? {
        let widgets = UsageOrchestrator.shared.widgets
        let store = DashboardStore.shared
        store.reload()
        return ActiveQuotaRisk.resolve(widgets, book: store.readError ? DashboardBook() : store.book,
                                       now: Date()).first { $0.id == id }
    }

    private func observe(_ widgets: [WidgetViewModel]) {
        let now = Date()
        let store = DashboardStore.shared
        let book = store.readError ? DashboardBook() : store.book
        let issues = ActiveQuotaRisk.resolve(widgets, book: book, now: now)
        let current = Set(widgets.compactMap { w -> AccountID? in
            guard let at = w.verifiedCallAt, (0..<180).contains(now.timeIntervalSince(at)) else { return nil }
            return w.id
        })
        let began = !current.subtracting(active).isEmpty
        active = current
        let riskChanged = issues != risks
        if riskChanged { risks = issues }
        if let latest {
            var report = StatusExport.make(widgets: widgets, now: now)
            // Preserve the activity timestamps used to exclude busy peers.
            for i in report.accounts.indices {
                report.accounts[i].burn = nil
            }
            if riskChanged || report.accounts != latest.readings.report.accounts {
                if let fresh = latest.replacingLimits(report, accounts: AccountStore.shared.accounts, now: now),
                   !DashboardStore.shared.readError {
                    update(fresh, book: DashboardStore.shared.book)
                } else {
                    self.latest = nil
                    starts.removeAll()
                    render()
                }
            }
        }
        if riskChanged { render() }
        let ready = widgets.contains { OrcaPreflight.services.contains($0.vendorID) && $0.readingIssue(at: now) == nil }
        let first = ready && !hadReading && latest == nil && !busy
        hadReading = ready
        if first || began { check(force: first) }
    }

    func check(force: Bool = false) {
        guard running else { return }
        if busy { pending = pending || force; return }
        guard force || Date().timeIntervalSince(lastCheck) >= 60 else { return }
        busy = true
        lastCheck = Date()
        Task {
            let fresh = try? await OrcaAccountReader.load(includeAgents: false)
            busy = false
            if pending { pending = false; check(force: true); return }
            if let fresh, running {
                let groups = DashboardStore.shared
                groups.reload()
                let rows = StatusExport.make(widgets: UsageOrchestrator.shared.widgets, now: Date())
                if !groups.readError, let current = fresh.replacingLimits(rows, accounts: AccountStore.shared.accounts, now: Date()) {
                    update(current, book: groups.book)
                    return
                }
            }
            starts.removeAll()
            latest = nil
            render()
        }
    }

    func update(_ fresh: OrcaPreflight, book: DashboardBook) {
        let now = Date()
        if let latest, fresh.checked < latest.checked { return }
        latest = fresh
        session.update(fresh.readings.report, accounts: fresh.readings.accounts)
        starts.removeAll()
        for vendor in OrcaPreflight.services {
            guard let advice = fresh.advice(vendor: vendor, book: book, minutes: 90, fable: false,
                                            now: now, session: session, reserved: Set(risks.compactMap { $0.backup?.id.short })) else { continue }
            starts[vendor] = .start(advice, checked: fresh.checked, now: now, minutes: 90)
        }
        render()
    }

    private func render() {
        let now = Date()
        let valid = risks.filter { $0.expires > now }.map { value in
            var risk = value
            if let backup = risk.backup, backup.expires <= now { risk.backup = nil }
            return risk
        }
        if valid != risks { risks = valid }
        starts = starts.filter { $0.value.until > now.timeIntervalSince1970 * 1000 }
        if let latest, now.timeIntervalSince(latest.checked) >= WorkForecast.maxAge { self.latest = nil }
        var next: OrcaBrief?
        if let risk = valid.first { next = .risk(risk, now: now) }
        else if focus != "all" { next = starts[focus] }
        else {
            let choices = OrcaPreflight.services.compactMap { starts[$0] }
            if choices.count > 1, let end = choices.map(\.until).min() {
                next = OrcaBrief(text: choices.map(\.text).joined(separator: "  /  "),
                                 tooltip: choices.map(\.tooltip).joined(separator: "  /  "),
                                 tone: choices.contains { $0.tone == "warning" } ? "warning" : "neutral",
                                 expiry: Date(timeIntervalSince1970: end / 1000))
            } else { next = choices.first }
        }
        if next != summary { summary = next }
        expiry?.cancel()
        let selectionEnd = latest.map { ($0.checked.timeIntervalSince1970 + WorkForecast.maxAge) * 1000 }
        let deadlines = [next?.until, selectionEnd].compactMap { $0 } + valid.map { ($0.backup?.expires ?? $0.expires).timeIntervalSince1970 * 1000 }
        if let end = deadlines.min() {
            let delay = max(0.05, end / 1000 - now.timeIntervalSince1970)
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.render()
            }
        }
        guard let requestID else { return }
        next?.nonce = requestID.uuidString.lowercased()
        guard next != lastWritten || next == nil else { return }
        let url = Self.directory.appendingPathComponent("summary.json")
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path else { return }
        do {
            if let next {
                try JSONEncoder().encode(next).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } else { _ = unlink(url.path) }
            lastWritten = next
        } catch { Log.app.warn("Orca summary unavailable") }
    }
}
