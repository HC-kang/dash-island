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
            guard folder.isFreeOfSymlinks else { return }
            try CredentialStore.createOwnerOnlyFolder(folder)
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
        onOrca(NSWorkspace.didActivateApplicationNotification) { $0.check() }
        onOrca(NSWorkspace.didTerminateApplicationNotification) {
            $0.lastCheck = .distantPast
            $0.dropAdvice()
        }
        UsageOrchestrator.shared.$widgets.throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.observe($0) }.store(in: &subscriptions)
        AccountStore.shared.$accounts.dropFirst().map { _ in }
            .merge(with: DashboardStore.shared.$book.dropFirst().map { _ in })
            .receive(on: RunLoop.main).sink { [weak self] in self?.invalidate() }.store(in: &subscriptions)
        receive(startup: true)
        if !busy && running { check() }
    }

    private func onOrca(_ name: Notification.Name, _ act: @escaping (OrcaGuardCenter) -> Void) {
        NSWorkspace.shared.notificationCenter.publisher(for: name)
            .receive(on: RunLoop.main).sink { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if let self, app?.bundleIdentifier == Self.bundle { act(self) }
            }.store(in: &subscriptions)
    }

    /// Withdraw the launch advice. A live quota risk stays on display.
    private func dropAdvice() {
        latest = nil
        starts.removeAll()
        render()
    }

    private func invalidate() {
        risks.removeAll()
        dropAdvice()
        if running { check(force: true) }
    }

    private func receive(startup: Bool = false) {
        let file = Self.directory.appendingPathComponent("request.json")
        guard file.isFreeOfSymlinks,
              let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, (info.fileSize ?? 1025) <= 1024,
              let data = try? Data(contentsOf: file), let request = try? JSONDecoder().decode(Request.self, from: data),
              request.nonce != requestID, startup || (0...30).contains(Date().timeIntervalSince1970 - request.at / 1000),
              request.agent == "all" || OrcaPreflight.services.contains(request.agent) else { return }
        requestID = request.nonce
        focus = request.agent
        dropAdvice()
        check(force: true)
    }

    func currentRisk(_ id: AccountID) -> ActiveQuotaRisk? {
        let widgets = UsageOrchestrator.shared.widgets
        let store = DashboardStore.shared
        store.reload()
        return ActiveQuotaRisk.resolve(widgets, book: store.readableBook, now: Date()).first { $0.id == id }
    }

    private func observe(_ widgets: [WidgetViewModel]) {
        let now = Date()
        let issues = ActiveQuotaRisk.resolve(widgets, book: DashboardStore.shared.readableBook, now: now)
        let current = Set(widgets.filter { w in
            w.verifiedCallAt.map { DialActivity.isRecent($0, at: now) } ?? false
        }.map(\.id))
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
                    dropAdvice()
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
            dropAdvice()
        }
    }

    func update(_ fresh: OrcaPreflight, book: DashboardBook) {
        let now = Date()
        if let latest, fresh.checked < latest.checked { return }
        latest = fresh
        session.update(fresh.readings)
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
        guard url.isFreeOfSymlinks else { return }
        do {
            if let next {
                try CredentialStore.writeOwnerOnly(JSONEncoder().encode(next), to: url)
            } else { _ = unlink(url.path) }
            lastWritten = next
        } catch { Log.app.warn("Orca summary unavailable") }
    }
}
