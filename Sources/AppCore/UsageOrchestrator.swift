import AppKit
import Combine
import Foundation

/// Polls vendor adapters for each account, computes burn, and publishes
/// presentation-ready `[WidgetViewModel]` on the main actor.
///
/// **Rate-limit philosophy** (Claude-first):
/// - Background: fixed 15m seed (no user interval picker).
/// - Expand: lazy refresh after dwell, debounced by max(120s, vendor minPoll).
/// - Prefer last-good snapshot over aggressive 429.
/// - Sleep: no network; wake: one poll after a 60s grace; lock: floor 30m;
///   launch: one seed poll.
@MainActor
final class UsageOrchestrator: ObservableObject {
    static let shared = UsageOrchestrator(
        accountStore: .shared,
        preferences: .shared
    )

    /// Background cadence for an account that is **not** burning. A quiet account's
    /// percentage does not move, so asking more often buys nothing and only spends
    /// request budget we want available for the accounts that are moving.
    nonisolated static let backgroundPollSeconds: TimeInterval = 15 * 60
    /// Background cadence for an account with captured activity since its last
    /// sample, or one that just jumped. Five-hour utilization can climb tens of
    /// percent in minutes, so a flat 15m is useless exactly when it matters.
    /// The vendor's own `minPollSeconds` is still the hard floor.
    nonisolated static let activePollSeconds: TimeInterval = 60
    /// Primary-window movement that counts as "this account is burning" even when
    /// no telemetry reached the collector (web use, or a process that predates it).
    nonisolated static let activeDeltaThreshold = 0.01
    /// Poll again soon after a window rolls over, so a full ring does not sit at
    /// 100% for a whole idle interval after it has actually reset.
    nonisolated static let postResetGrace: TimeInterval = 120
    /// Scheduler tick. Deliberately shorter than the shortest poll interval —
    /// `isDue` enforces the real per-account spacing. A tick equal to the interval
    /// aliased to ~2×: `lastFetchAt` was stamped *after* the HTTP round trip, so the
    /// next tick was always a few hundred ms early and skipped the account. Now the
    /// stamp is the fetch start and `isDue` allows `dueTolerance` of slack.
    nonisolated static let schedulerTickSeconds: TimeInterval = 20
    /// Expand/lazy floor — never more often than this even if minPoll is lower.
    nonisolated static let expandDebounceFloor: TimeInterval = 120
    /// Max concurrent vendor HTTP fetches (multi-account spike control).
    nonisolated static let maxFetchConcurrency = 2
    /// First local quiet window after a 429 when the vendor omits Retry-After.
    /// Was 2h, which turned a single usage 429 into a 2h blackout and forced the
    /// whole product to poll slowly. The streak below is the multiplicative half
    /// of the backoff; a success clears it (`apply`), which is the additive half.
    nonisolated static let rateLimitCooldown: TimeInterval = 15 * 60
    /// Cap for *local* streak backoff (15m/30m/1h/2h/4h). Retry-After may exceed it.
    nonisolated static let rateLimitCooldownMax: TimeInterval = 6 * 60 * 60
    /// After auth failure, back off so we do not 401-spam overnight.
    nonisolated static let authFailureCooldown: TimeInterval = 30 * 60
    /// While the Mac is asleep / screen locked, floor poll spacing.
    nonisolated static let inactivePollFloor: TimeInterval = 30 * 60
    /// First retry after a network error, then doubling. Without it an idle
    /// account waited the full 15m after one DNS blip or a wake before Wi-Fi.
    nonisolated static let transientRetryBase: TimeInterval = 60
    /// Backoff cap; stays below `backgroundPollSeconds` so a failure never
    /// makes an account slower than idle.
    nonisolated static let transientRetryMax: TimeInterval = 8 * 60

    enum PollMode: Equatable, Sendable {
        /// Timer / wake: `backgroundPollSeconds` × minPoll.
        case background
        /// Island expanded (after dwell): fresher, but still minPoll-floor.
        case expand
        /// Manual refresh — still respects minPoll unless cooldowns cleared by `refresh()`.
        case force

        fileprivate var rank: Int {
            switch self {
            case .background: return 0
            case .expand: return 1
            case .force: return 2
            }
        }
    }

    /// What to run after the poll in flight. Event polls (`forceActive`:
    /// launch, wake, account change, expand, refresh) are queued, the strongest
    /// wins; plain timer ticks just wait for the next tick.
    nonisolated static func queuedPoll(
        pending: PollMode?,
        incoming: PollMode,
        forceActive: Bool
    ) -> PollMode? {
        guard forceActive else { return pending }
        guard let pending else { return incoming }
        return incoming.rank > pending.rank ? incoming : pending
    }

    @Published private(set) var widgets: [WidgetViewModel] = []
    @Published private(set) var loading = false
    @Published private(set) var lastUpdated: Date?
    /// Per-account last request outcome (status popover).
    @Published private(set) var fetchStatuses: [AccountFetchStatus] = []
    /// Rough request budget line for status UI.
    @Published private(set) var budgetCaption: String = ""

    private let accountStore: AccountStore
    private let preferences: PreferencesStore

    /// Last successful (error-free) snapshot per account — drives rings + burn.
    private var workHistory: [AccountID: WorkHistory] = [:]
    private var restored: Set<AccountID> = []
    private var lastGood: [AccountID: UsageSnapshot] = [:]
    /// Per-account EWMA burn smoother (sample ring + smoothed needle ratio).
    private var burnByAccount: [AccountID: BurnSmoother] = [:]
    /// Per-account needle signal provenance.
    private var burnSourceByAccount: [AccountID: BurnSignalSource] = [:]
    /// Wall-clock of last fetch attempt (success or failure).
    private var lastFetchAt: [AccountID: Date] = [:]
    /// Wall-clock of last **successful** fetch per account.
    private var lastSuccessAt: [AccountID: Date] = [:]
    /// Soft / terminal error retained for captions.
    private var lastError: [AccountID: UsageError] = [:]
    /// Per-account 429 / auth cooldown end times.
    private var cooldownUntil: [AccountID: Date] = [:]
    /// Retry time a soft failure named (`UsageSnapshot.retryAt`). The account
    /// is due then, not one idle interval later (`isDue`).
    private var retryDueAt: [AccountID: Date] = [:]
    /// Consecutive rate-limit hits → longer quiet windows (1×, 2×, 3× base… capped).
    private var rateLimitStreak: [AccountID: Int] = [:]
    /// Consecutive network errors → short retry backoff (`transientRetryWait`).
    private var networkFailureStreak: [AccountID: Int] = [:]
    /// Soft notices (token expiring soon).
    private var lastNotice: [AccountID: String] = [:]
    /// Between-poll ring extension learned from captured local spend.
    private var projectionByAccount: [AccountID: UsageProjection] = [:]
    /// Cached collector identity per account (file read, not per tick).
    private var projectionIdentity: [AccountID: String] = [:]
    private var recentCalls: [AccountID: AccountUsageReader.Activity] = [:]
    private var checkingCalls = false
    /// Primary-window movement between the last two API samples. Keeps a burning
    /// account fast even when the collector never saw its calls.
    private var lastPrimaryDelta: [AccountID: Double] = [:]

    private var timer: Timer?
    /// Local-only Claude needle tick (no network).
    private var burnTimer: Timer?
    /// Read positions for local Claude logs; lives as long as the orchestrator.
    private let claudeLogCache = ClaudeActivity.LogCache(discovery: ClaudeLogDiscovery())
    /// One local log scan at a time (it runs off the main actor).
    private var burnScanInFlight = false
    private var cancellables = Set<AnyCancellable>()
    private var powerObservers: [NSObjectProtocol] = []
    private var started = false
    private var polling = false
    /// Event poll that arrived while `polling`; runs right after (`queuedPoll`).
    private var pendingPoll: PollMode?
    /// Guards against applying a result fetched with replaced credentials.
    private var generations = PollGenerations()
    /// Accounts with a fetch running right now (`beginReauth` waits for them).
    private var fetchingNow: Set<AccountID> = []
    /// True between willSleep and didWake — skip network polls.
    private var systemAsleep = false
    /// Screen locked (optional extra inactive floor when awake).
    private var screenLocked = false
    /// Network polls wait until this instant after a wake (`WakeScheduling`).
    private var wakeGraceUntil: Date?
    /// The one poll scheduled for the end of the wake grace.
    private var wakePollTask: Task<Void, Never>?
    /// When the repeating scheduler timer should fire next; a much later fire
    /// is the catch-up fire of a sleep.
    private var nextExpectedTick: Date?

    /// How often to re-read local Claude session logs for the needle.
    nonisolated static let localBurnSeconds: TimeInterval = 60

    init(accountStore: AccountStore, preferences: PreferencesStore) {
        self.accountStore = accountStore
        self.preferences = preferences
    }

    // MARK: - Lifecycle

    /// Begin observing accounts/prefs and polling. Idempotent.
    func startAutoRefresh() {
        guard !started else {
            // Still kick a poll in case accounts loaded after a prior empty start.
            rebuildWidgets()
            Task { await pollDueAccounts(mode: .background, forceActive: true) }
            return
        }
        started = true

        accountStore.$accounts
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // Always rebuild so reorder (same set, new order) is reflected.
                self?.onAccountsChanged()
            }
            .store(in: &cancellables)

        preferences.$displayMode
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildWidgets()
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            forName: .dashIslandVendorStatusChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rebuildWidgets() }
        }

        installPowerObservers()
        rescheduleTimer()
        #if !ISLAND_PREVIEW
        rescheduleBurnTimer()
        #endif
        VendorStatusStore.shared.start()
        rebuildWidgets()
        // Seed both rings and recent local activity without waiting for the first API delta.
        Task {
            await pollDueAccounts(mode: .background, forceActive: true)
            await refreshRecentCalls()
        }
    }

    func stopAutoRefresh() {
        timer?.invalidate()
        timer = nil
        burnTimer?.invalidate()
        burnTimer = nil
        VendorStatusStore.shared.stop()
        let wsnc = NSWorkspace.shared.notificationCenter
        let dnc = DistributedNotificationCenter.default()
        for token in powerObservers {
            wsnc.removeObserver(token)
            dnc.removeObserver(token)
        }
        powerObservers.removeAll()
        cancellables.removeAll()
        started = false
        polling = false
        pendingPoll = nil
        wakePollTask?.cancel()
        wakePollTask = nil
        wakeGraceUntil = nil
    }

    /// Force a poll. Optionally mark one account immediately due (e.g. after reauth).
    /// Only a completed sign-in or reset invalidates the per-account gates.
    func refresh(accountID: AccountID? = nil) {
        if let accountID {
            lastFetchAt[accountID] = nil
            cooldownUntil[accountID] = nil
            retryDueAt[accountID] = nil
            // Reauth: a fetch still running used the old credentials; drop its result.
            generations.bump(accountID)
            resetIdentityState(accountID)
        }
        rebuildWidgets()
        Task { await pollDueAccounts(mode: .force, forceActive: true) }
    }

    /// After a reauth the slot may hold a different login. Never carry signals
    /// from the old identity over: the cached collector identity, the projection
    /// and its activity delta, and the burn history go. Last-good rings go only
    /// when both identities are known and differ; otherwise the forced poll
    /// replaces them.
    private func resetIdentityState(_ id: AccountID) {
        workHistory[id] = nil
        let old = projectionIdentity[id]
        projectionIdentity[id] = nil
        recentCalls[id] = nil
        projectionByAccount[id] = nil
        lastPrimaryDelta[id] = nil
        burnByAccount[id] = nil
        burnSourceByAccount[id] = nil
        guard let account = accountStore.accounts.first(where: { $0.id == id }),
              Self.projectableVendors.contains(account.vendorID)
        else { return }
        let home = CredentialStore.directoryURL(for: account.credentialRef)
        let new = AccountUsageReader.identity(provider: account.vendorID, home: home)
        if Self.reauthDropsLastGood(oldIdentity: old, newIdentity: new) {
            lastGood[id] = nil
            lastSuccessAt[id] = nil
            lastNotice[id] = nil
            // Or `restoreLastGoodSnapshots` would reload the old login's rings.
            CredentialStore.removeLastGoodUsage(inDirectory: home)
            Log.accounts.info("reauth account=\(id.short) identity=changed lastGood=dropped")
        }
    }

    nonisolated static func reauthDropsLastGood(oldIdentity: String?, newIdentity: String?) -> Bool {
        guard let oldIdentity, let newIdentity else { return false }
        return oldIdentity != newIdentity
    }

    /// Longest wait for a fetch that was already running when reauth started.
    nonisolated static let reauthFetchWait: TimeInterval = 30

    /// Reauthenticate is about to start. The adapter moves the session files
    /// aside while the sign-in runs; a poll then read "no credentials" and left
    /// a false red reauth with a 30m cooldown after Cancel. Hold this account
    /// until `endReauth`, and let a fetch already running finish first: its
    /// token refresh could write a file the login wait takes for the new sign-in.
    func beginReauth(accountID: AccountID) async {
        generations.hold(accountID)
        Log.poll.info("hold account=\(accountID.short) reason=reauth")
        let deadline = Date().addingTimeInterval(Self.reauthFetchWait)
        while fetchingNow.contains(accountID), Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Reauth ended, with any outcome. After a success the files hold a new
    /// session: poll it now. After Cancel or a failure the old files are back
    /// and no poll ran on the gap, so the normal schedule goes on.
    func endReauth(accountID: AccountID, succeeded: Bool) {
        generations.release(accountID)
        Log.poll.info("release account=\(accountID.short) reason=reauth succeeded=\(succeeded)")
        if succeeded {
            refresh(accountID: accountID)
        } else {
            rebuildWidgets()
        }
    }

    /// Island became expanded (caller should dwell ~400ms first). Lazy refresh
    /// stale accounts without clearing 429/auth cooldowns.
    #if ISLAND_COMPARE
    private(set) var comparisonRefreshes = 0
    #endif

    func onIslandExpanded() {
        #if ISLAND_COMPARE
        comparisonRefreshes += 1
        #else
        Task { await pollDueAccounts(mode: .expand, forceActive: true) }
        #endif
    }

    #if ISLAND_COMPARE
    /// Only in the noninteractive benchmark. Use the exported activity and
    /// fail on a report/cache race instead of substituting made-up gauges.
    func restoreForComparison(_ report: StatusExport) throws {
        try accountStore.readForComparison()
        guard !started, !report.accounts.isEmpty,
              accountStore.accounts.count == report.accounts.count else { throw CocoaError(.fileReadCorruptFile) }
        for (account, row) in zip(accountStore.accounts, report.accounts) {
            guard account.id.short == row.id, account.vendorID == row.vendor, account.label == row.label,
                  UUID(uuidString: account.credentialRef) != nil else { throw CocoaError(.fileReadCorruptFile) }
            if !row.windows.isEmpty {
                let file = CredentialStore.lastGoodUsageURL(for: account.credentialRef)
                guard file.resolvingSymlinksInPath().path == file.standardizedFileURL.path,
                      let cached = Self.loadLastGood(from: file), let date = row.lastSuccessAt,
                      DashboardReadings.matchesReport(row, snapshot: cached, date: date)
                else { throw CocoaError(.fileReadCorruptFile) }
                lastGood[account.id] = cached.restoredForDisplay(vendor: account.vendorID)
                lastSuccessAt[account.id] = date
            }
            var widget = makeViewModel(account: account, mode: preferences.displayMode)
            widget.recentCallAt = row.recentCallAt
            widget.lastIncreaseAt = row.lastIncreaseAt
            widget.burnRatio = row.burn ?? 0
            widget.health = row.health == "error" ? .error : row.health == "warn" ? .warn : .ok
            widget.latestFailed = row.health == "error"
            widgets.append(widget)
        }
        let actual = try UsageOverview.read(StatusExport.encode(.make(widgets: widgets, now: report.generatedAt)))
        guard actual.accounts.map(\.windows) == report.accounts.map(\.windows) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        lastUpdated = report.generatedAt
    }
    #endif

    /// Hold network polls for `WakeScheduling.graceDelay`, then poll once.
    /// Called by the wake notification and by an overdue scheduler tick;
    /// whichever comes second restarts the same grace.
    private func beginWakeGrace(now: Date) {
        wakeGraceUntil = now.addingTimeInterval(WakeScheduling.graceDelay)
        wakePollTask?.cancel()
        wakePollTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(WakeScheduling.graceDelay * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.systemAsleep else { return }
            self.wakePollTask = nil
            // The sleep clock and the wall clock can disagree by a hair.
            self.wakeGraceUntil = nil
            await self.pollDueAccounts(mode: .background, forceActive: true)
        }
    }

    private func schedulerTick() async {
        let now = Date()
        let expected = nextExpectedTick
        nextExpectedTick = now.addingTimeInterval(Self.schedulerTickSeconds)
        // The run loop delivers one catch-up fire right at wake, sometimes before
        // (or without) the wake notification. A timer that fired at all means
        // the Mac is awake.
        if WakeScheduling.isOverdueFire(now: now, expected: expected) {
            Log.poll.info("power event=wake source=overdueTick late=\(Int(now.timeIntervalSince(expected ?? now)))s")
            systemAsleep = false
            beginWakeGrace(now: now)
            return
        }
        Task { await refreshRecentCalls() }
        await pollDueAccounts(mode: .background)
    }

    private func installPowerObservers() {
        let wsnc = NSWorkspace.shared.notificationCenter
        powerObservers.append(
            wsnc.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    Log.poll.info("power event=sleep")
                    self?.systemAsleep = true
                    self?.wakePollTask?.cancel()
                    self?.wakePollTask = nil
                }
            }
        )
        powerObservers.append(
            wsnc.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    Log.poll.info("power event=wake")
                    self?.systemAsleep = false
                    self?.beginWakeGrace(now: Date())
                }
            }
        )
        let dnc = DistributedNotificationCenter.default()
        powerObservers.append(
            dnc.addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    Log.poll.info("power event=lock")
                    self?.screenLocked = true
                }
            }
        )
        powerObservers.append(
            dnc.addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    Log.poll.info("power event=unlock")
                    self?.screenLocked = false
                }
            }
        )
    }

    // MARK: - Polling

    private func rescheduleTimer() {
        timer?.invalidate()
        let seconds = Self.schedulerTickSeconds
        let t = Timer(timeInterval: max(1, seconds), repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.schedulerTick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        nextExpectedTick = Date().addingTimeInterval(max(1, seconds))
    }

    private func rescheduleBurnTimer() {
        burnTimer?.invalidate()
        let t = Timer(timeInterval: Self.localBurnSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.sampleLocalBurnActivity()
                await self?.refreshProjections()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        burnTimer = t
    }

    private func onAccountsChanged() {
        pruneState()
        restoreLastGoodSnapshots()
        rebuildWidgets()
        Task { await pollDueAccounts(mode: .background, forceActive: true) }
    }

    /// **No network.** Refresh Claude needles from local session logs only.
    /// Prefers managed `CLAUDE_CONFIG_DIR` project trees per account; host-wide fallback.
    /// The scan reads and parses files, so it runs off the main actor; only the
    /// ratios come back here. It no longer skips while a poll is in flight: both
    /// timers fire on the same second, so that guard dropped most samples of a
    /// busy account.
    private func sampleLocalBurnActivity() async {
        guard !burnScanInFlight, !systemAsleep else { return }
        let targets = accountStore.accounts
            .filter { $0.vendorID == "claude" && !generations.isHeld($0.id) }
            .map { (id: $0.id, dir: CredentialStore.directoryURL(for: $0.credentialRef),
                    generation: generations.current($0.id), since: $0.lastAuthenticatedAt ?? $0.createdAt) }
        guard !targets.isEmpty else { return }
        burnScanInFlight = true
        defer { burnScanInFlight = false }

        let now = Date()
        let cache = claudeLogCache
        let signals = await Task.detached(priority: .utility) {
            let out = targets.map {
                ClaudeActivity.liveBurn(now: now, configDir: $0.dir, cache: cache, since: $0.since)
            }
            cache.evict(unseenSince: now.addingTimeInterval(-3600))
            return out
        }.value

        let live = Set(accountStore.accounts.map(\.id))
        var changed = false
        for (target, signal) in zip(targets, signals) {
            let id = target.id
            guard signal.ratio > 0, let lastCall = signal.lastCall, lastCall >= target.since,
                  generations.accepts(id, generation: target.generation, live: live) else { continue }
            var smoother = burnByAccount[id] ?? BurnSmoother()
            let before = smoother.current.ratio
            if smoother.lastLocalCallAt != lastCall { changed = true }
            _ = smoother.noteLiveActivity(ratio: signal.ratio, at: now, lastCall: lastCall)
            burnByAccount[id] = smoother
            mergeBurnSource(accountID: id, local: true)
            if abs(smoother.current.ratio - before) > 1e-6 { changed = true }
        }
        if changed { rebuildWidgets() }
    }

    private func mergeBurnSource(accountID: AccountID, api: Bool = false, local: Bool = false) {
        let prev = burnSourceByAccount[accountID] ?? .none
        var hasAPI = (prev == .api || prev == .both)
        var hasLocal = (prev == .local || prev == .both)
        if api { hasAPI = true }
        if local { hasLocal = true }
        switch (hasAPI, hasLocal) {
        case (true, true): burnSourceByAccount[accountID] = .both
        case (true, false): burnSourceByAccount[accountID] = .api
        case (false, true): burnSourceByAccount[accountID] = .local
        case (false, false): burnSourceByAccount[accountID] = BurnSignalSource.none
        }
    }

    private func pushBurn(accountID: AccountID, snapshot: UsageSnapshot) {
        let burnWin = snapshot.preferredBurnWindow
        guard burnWin.isReported, burnWin.cached != true else { return }
        // Observation time = now (not fetch-start). Micro-polls 60s apart need real Δt.
        let observedAt = Date()
        var smoother = burnByAccount[accountID] ?? BurnSmoother()
        let before = smoother.current.ratio
        let result = smoother.push(
            BurnSample(
                usedFraction: burnWin.usedFraction,
                at: observedAt,
                resetAt: burnWin.resetAt,
                kind: burnWin.kind,
                usedTokens: burnWin.usedTokens,
                limitTokens: burnWin.limitTokens,
                model: burnWin.burnModelID ?? burnWin.modelScope ?? burnWin.labelOverride
            )
        )
        burnByAccount[accountID] = smoother
        // Positive API-derived movement (ratio rose from a sample Δ).
        if result.ratio > before + 0.02 || (before < 0.03 && result.ratio > 0.05) {
            mergeBurnSource(accountID: accountID, api: true)
        }
        Log.burn.debug(
            "sample account=\(accountID.short) kind=\(burnWin.kind.rawValue) u=\(String(format: "%.4f", burnWin.usedFraction)) abs=\(burnWin.hasAbsoluteCounters ? "y" : "n") ratio=\(String(format: "%.3f", result.ratio)) samples=\(result.sampleCount)"
        )
    }

    private func pruneState() {
        let live = Set(accountStore.accounts.map(\.id))
        workHistory = workHistory.filter { live.contains($0.key) }
        restored.formIntersection(live)
        lastGood = lastGood.filter { live.contains($0.key) }
        burnByAccount = burnByAccount.filter { live.contains($0.key) }
        burnSourceByAccount = burnSourceByAccount.filter { live.contains($0.key) }
        lastFetchAt = lastFetchAt.filter { live.contains($0.key) }
        lastSuccessAt = lastSuccessAt.filter { live.contains($0.key) }
        lastError = lastError.filter { live.contains($0.key) }
        lastNotice = lastNotice.filter { live.contains($0.key) }
        cooldownUntil = cooldownUntil.filter { live.contains($0.key) }
        retryDueAt = retryDueAt.filter { live.contains($0.key) }
        rateLimitStreak = rateLimitStreak.filter { live.contains($0.key) }
        networkFailureStreak = networkFailureStreak.filter { live.contains($0.key) }
        projectionByAccount = projectionByAccount.filter { live.contains($0.key) }
        projectionIdentity = projectionIdentity.filter { live.contains($0.key) }
        recentCalls = recentCalls.filter { live.contains($0.key) }
        lastPrimaryDelta = lastPrimaryDelta.filter { live.contains($0.key) }
        generations.prune(live: live)
    }

    /// Reload error-free rings from disk so restart + soft quiet keeps gauges.
    private func restoreLastGoodSnapshots() {
        var restored = 0
        for account in accountStore.accounts where lastGood[account.id] == nil {
            #if ISLAND_PREVIEW
            let home = CredentialStore.directoryURL(for: account.credentialRef)
            guard let bound = CodexAppServer.boundID(home), CodexAppServer.localID(home) == bound else { continue }
            #endif
            let url = CredentialStore.lastGoodUsageURL(for: account.credentialRef)
            guard let snapshot = Self.loadLastGood(from: url) else { continue }
            self.restored.insert(account.id)
            lastGood[account.id] = snapshot.restoredForDisplay(vendor: account.vendorID)
            lastSuccessAt[account.id] = snapshot.fetchedAt
            lastNotice[account.id] = String(localized: "saved last-good · checking live usage")
            lastUpdated = max(lastUpdated ?? .distantPast, snapshot.fetchedAt)
            restored += 1
        }
        if restored > 0 { Log.accounts.info("lastGood restore count=\(restored)") }
    }

    private func persistLastGood(accountID: AccountID, snapshot: UsageSnapshot) {
        guard let account = accountStore.accounts.first(where: { $0.id == accountID }) else { return }
        if !Self.saveLastGood(
            snapshot,
            to: CredentialStore.lastGoodUsageURL(for: account.credentialRef)
        ) {
            Log.accounts.warn("lastGood persist failed account=\(accountID.short)")
        }
    }

    /// Dashboard reads never invalidate an auth or rate-limit gate. Wait for
    /// unrelated work without changing the scope of an already queued poll.
    func refreshDashboard(scope: Set<String>, manual: Bool) async -> Bool {
        guard !scope.isEmpty, !systemAsleep, !screenLocked else { return false }
        if manual {
            for _ in 0..<200 where polling {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
        }
        guard !Task.isCancelled, !polling, !systemAsleep, !screenLocked,
              !WakeScheduling.holdsPoll(now: Date(), graceUntil: wakeGraceUntil, manual: manual) else { return false }
        let ids = Self.dashboardTargets(accountStore.accounts, scope: scope, attempts: lastFetchAt,
                                        now: Date(), manual: manual)
        guard !ids.isEmpty else { return false }
        // The window may close or move to another group during a request.
        // Keep the network batch alive so UI cancellation cannot look like a vendor error.
        return await Task { @MainActor in
            guard !self.polling, !self.systemAsleep, !self.screenLocked else { return false }
            let previous = self.lastFetchAt
            await self.pollDueAccounts(mode: manual ? .force : .expand, forceActive: true, scope: ids)
            let changed = ids.contains { self.lastFetchAt[$0] != previous[$0] }
            if changed || manual { StatusFile.shared.publish(self.widgets) }
            return changed
        }.value
    }

    private func pollDueAccounts(mode: PollMode = .background, forceActive: Bool = false,
                                 scope: Set<AccountID>? = nil) async {
        // Coalesce overlapping ticks (timer may fire while a slow adapter runs).
        // A user or event request is queued and runs right after, never dropped.
        guard !polling else {
            let queued = Self.queuedPoll(pending: pendingPoll, incoming: mode, forceActive: forceActive)
            if queued != pendingPoll {
                pendingPoll = queued
                Log.poll.debug("tick queue reason=inflight mode=\(mode)")
            } else {
                Log.poll.debug("tick skip reason=inflight mode=\(mode)")
            }
            return
        }
        // While asleep, never hit vendor APIs (wake handler resumes).
        if systemAsleep, !forceActive {
            Log.poll.debug("tick skip reason=asleep mode=\(mode)")
            return
        }
        // Just woke: the wake poll at the end of the grace covers everyone.
        if WakeScheduling.holdsPoll(now: Date(), graceUntil: wakeGraceUntil, manual: mode == .force) {
            Log.poll.debug("tick skip reason=wakeGrace mode=\(mode)")
            return
        }

        polling = true
        defer { polling = false }
        await runPoll(mode: mode, forceActive: forceActive, scope: scope)
        while let next = pendingPoll {
            pendingPoll = nil
            if WakeScheduling.holdsPoll(now: Date(), graceUntil: wakeGraceUntil, manual: next == .force) {
                continue
            }
            await runPoll(mode: next, forceActive: true)
        }
    }

    private func runPoll(mode: PollMode, forceActive: Bool, scope: Set<AccountID>? = nil) async {
        let accounts = accountStore.accounts
        guard !accounts.isEmpty else {
            if !widgets.isEmpty { widgets = [] }
            if !budgetCaption.isEmpty { budgetCaption = "" }
            return
        }

        let now = Date()
        // Free expired cooldown slots only — keep lastError until a *success*
        // so we do not look healthy, re-hit the vendor, and paint red again.
        expireCooldowns(now: now)

        let inactive = screenLocked && !forceActive && mode == .background
        var due: [Account] = []
        for account in accounts {
            if let scope, !scope.contains(account.id) { continue }
            if generations.isHeld(account.id) {
                Log.poll.debug("skip account=\(account.id.short) reason=reauth")
                continue
            }
            if let until = cooldownUntil[account.id], now < until {
                continue
            }
            let minPoll = TimeInterval(
                VendorRegistry.adapter(for: account.vendorID)?.minPollSeconds ?? 300
            )
            let interval: TimeInterval
            switch mode {
            case .background:
                interval = backgroundInterval(for: account, now: now, screenLocked: inactive)
            case .expand:
                // Expand is lazy refresh — still respect rate-limit quiet windows
                // (do not let hover thrash OAuth token endpoints).
                interval = Self.expandInterval(minPoll: minPoll)
            case .force:
                interval = minPoll
            }

            if (lastFetchAt[account.id].map { now.timeIntervalSince($0) >= minPoll } ?? true), Self.isDue(
                lastFetch: lastFetchAt[account.id],
                now: now,
                userInterval: interval,
                minPoll: minPoll,
                tolerance: Self.dueTolerance,
                retryAt: retryDueAt[account.id]
            ) {
                due.append(account)
            } else {
                Log.poll.debug("skip account=\(account.id.short) reason=interval every=\(Int(interval))s")
            }
        }

        guard !due.isEmpty else {
            rebuildWidgets()
            return
        }

        // Only a poll that goes to the network shows the spinner.
        loading = true
        defer { loading = false }
        Log.poll.info("tick mode=\(mode) due=\(due.count)/\(accounts.count) locked=\(inactive)")
        await fetchAccounts(due)
    }

    /// At most `maxFetchConcurrency` requests in flight. A slot frees as soon as
    /// its account answers, and each result is applied on arrival, so one slow
    /// vendor holds one slot instead of the whole batch.
    private func fetchAccounts(_ accounts: [Account]) async {
        await Self.forEachBounded(
            accounts,
            limit: Self.maxFetchConcurrency,
            start: { queued -> FetchJob? in
                // Read the account again: it may have been removed or reauthed
                // (new credentialRef) while it waited for a slot.
                guard let account = self.accountStore.accounts.first(where: { $0.id == queued.id }),
                      !self.generations.isHeld(account.id)
                else {
                    return nil
                }
                self.fetchingNow.insert(account.id)
                return FetchJob(account: account, startedAt: Date(), generation: self.generations.current(account.id))
            },
            work: { job in await Self.fetchOne(job.account) },
            finish: { job, snapshot in
                let id = job.account.id
                self.fetchingNow.remove(id)
                let live = Set(self.accountStore.accounts.map(\.id))
                guard self.generations.accepts(id, generation: job.generation, live: live) else {
                    Log.poll.info("discard account=\(id.short) reason=stale")
                    return
                }
                let applyAt = Date()
                self.apply(accountID: id, snapshot: snapshot, startedAt: job.startedAt, now: applyAt)
                if snapshot.error == nil || self.lastUpdated == nil {
                    self.lastUpdated = applyAt
                }
                self.rebuildWidgets()
            }
        )
    }

    private struct FetchJob: Sendable {
        let account: Account
        /// Spacing is measured start to start. Stamping after the round trip
        /// made every interval one fetch longer than asked.
        let startedAt: Date
        /// `PollGenerations.current` when the fetch started.
        let generation: Int
    }

    nonisolated private static func fetchOne(_ account: Account) async -> UsageSnapshot {
        let started = Date()
        let snapshot: UsageSnapshot
        if let adapter = VendorRegistry.adapter(for: account.vendorID) {
            snapshot = await adapter.fetchUsage(account.credentialRef)
        } else {
            snapshot = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0, kind: .unknown),
                secondary: nil,
                plan: nil,
                fetchedAt: Date(),
                error: .unavailable("unknown vendor")
            )
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let line = "usage vendor=\(account.vendorID) account=\(account.id.short) ms=\(ms)"
        let outcome: String
        switch snapshot.error {
        case nil: outcome = "ok"
        case .rateLimited?: outcome = "rateLimited"
        case .authRequired?: outcome = "authRequired"
        case .network?: outcome = "network"
        case .parse?: outcome = "parse"
        case .unavailable?: outcome = "unavailable"
        }
        if let error = snapshot.error {
            // The one failure line per fetch (adapters no longer log their own).
            // Error payloads are app-built strings, never response bodies.
            Log.fetch.warn("\(line) outcome=\(outcome) error=\(String(describing: error))")
        } else {
            Log.fetch.info("\(line) outcome=\(outcome)")
        }
        return snapshot
    }

    /// Run `work` for each item with at most `limit` jobs in flight. `start`
    /// runs on the caller's actor right before an item starts (nil skips it);
    /// `finish` runs there as soon as that job's result lands.
    /// Main actor on purpose: `isolated (any Actor)? = #isolation` let `finish`
    /// run on a cooperative thread, and two threads publishing at once
    /// deadlocked Combine's lock (hang 2026-11-23, sampled).
    @MainActor
    static func forEachBounded<Item, Job: Sendable, Result: Sendable>(
        _ items: [Item],
        limit: Int,
        start: (Item) -> Job?,
        work: @escaping @Sendable (Job) async -> Result,
        finish: (Job, Result) -> Void
    ) async {
        var waiting = items[...]
        await withTaskGroup(of: (Job, Result).self) { group in
            var running = 0
            while true {
                while running < max(1, limit), let item = waiting.popFirst() {
                    guard let job = start(item) else { continue }
                    group.addTask { (job, await work(job)) }
                    running += 1
                }
                guard let (job, result) = await group.next() else { break }
                running -= 1
                finish(job, result)
            }
        }
    }

    private func apply(accountID: AccountID, snapshot: UsageSnapshot, startedAt: Date, now: Date) {
        lastFetchAt[accountID] = startedAt
        retryDueAt[accountID] = nil

        // Any answer from the vendor, good or bad, ends a network outage.
        if case .network = snapshot.error {
            let streak = (networkFailureStreak[accountID] ?? 0) + 1
            networkFailureStreak[accountID] = streak
            // isDue floors every interval at the vendor's minPoll, so log the wait that
            // actually applies (agy: 300 s), not the raw backoff step.
            let vendor = accountStore.accounts.first { $0.id == accountID }?.vendorID ?? ""
            let minPoll = TimeInterval(VendorRegistry.adapter(for: vendor)?.minPollSeconds ?? 300)
            let wait = max(Self.transientRetryWait(streak: streak), minPoll)
            cooldownUntil[accountID] = now.addingTimeInterval(wait)
            Log.poll.info("retry account=\(accountID.short) kind=network streak=\(streak) in=\(Int(wait))s")
        } else {
            networkFailureStreak[accountID] = nil
        }

        if let error = snapshot.error {
            workHistory[accountID] = nil
            if error == .parse(CodexAppServer.mismatch) {
                lastGood[accountID] = nil
                lastSuccessAt[accountID] = nil
                if let account = accountStore.accounts.first(where: { $0.id == accountID }) {
                    CredentialStore.removeLastGoodUsage(inDirectory: CredentialStore.directoryURL(for: account.credentialRef))
                }
            }
            lastError[accountID] = error
            let kind = UsageSnapshotMerge.failureKind(error)

            switch error {
            case .rateLimited(let retryAfter):
                let streak = (rateLimitStreak[accountID] ?? 0) + 1
                rateLimitStreak[accountID] = streak
                let wait = Self.rateLimitWait(streak: streak, retryAfter: retryAfter, now: now)
                cooldownUntil[accountID] = now.addingTimeInterval(wait)
                Log.poll.info("cooldown account=\(accountID.short) kind=429 streak=\(streak) wait=\(Int(wait / 60))m")
            case .authRequired:
                // Stop overnight 401 loops; user reauth / manual refresh clears this.
                cooldownUntil[accountID] = now.addingTimeInterval(Self.authFailureCooldown)
                Log.poll.info("cooldown account=\(accountID.short) kind=auth wait=\(Int(Self.authFailureCooldown / 60))m")
            case .unavailable where kind == .soft:
                // Retry exactly when the token gate opens; otherwise short spacing
                // so we do not thrash oauth/token.
                // Log only when a cooldown is actually set, not when one already runs.
                if let retryAt = snapshot.retryAt {
                    cooldownUntil[accountID] = retryAt
                    retryDueAt[accountID] = retryAt
                    Log.poll.info("cooldown account=\(accountID.short) kind=soft wait=\(Int(retryAt.timeIntervalSince(now) / 60))m source=retryAt")
                } else if cooldownUntil[accountID] == nil {
                    cooldownUntil[accountID] = now.addingTimeInterval(30 * 60)
                    Log.poll.info("cooldown account=\(accountID.short) kind=soft wait=30m source=default")
                }
            default:
                break
            }

            // Never write an *error* snapshot into lastGood — that paints a fake 0%
            // ring ("token quiet" with empty gauge). Only error-free samples are last-good.
            if UsageSnapshotMerge.shouldRetainPreviousRings(previous: lastGood[accountID]) {
                if kind == .soft {
                    lastNotice[accountID] = UsageSnapshotMerge.softStaleNotice(for: error)
                } else {
                    lastNotice[accountID] = nil
                }
            } else {
                // No prior good sample: leave lastGood nil (skeleton), error caption only.
                lastNotice[accountID] = nil
            }
            return
        }

        // Success: clear error + cooldown + streak, push burn smoother.
        lastError[accountID] = nil
        cooldownUntil[accountID] = nil
        rateLimitStreak[accountID] = nil
        lastNotice[accountID] = snapshot.notice
        // Placeholder sample (vendor reported no windows): never replace real rings,
        // never persist it, never push its fake 0% into the burn smoother.
        guard snapshot.primary.isReported else {
            lastError[accountID] = .parse(String(localized: "Incomplete limits"))
            workHistory[accountID] = nil
            return
        }
        if lastGood[accountID]?.primary.kind != snapshot.primary.kind {
            projectionByAccount[accountID] = nil
        }
        if let previous = lastGood[accountID],
           previous.primary.kind == snapshot.primary.kind,
           previous.primary.resetAt == snapshot.primary.resetAt
        {
            lastPrimaryDelta[accountID] = max(
                0,
                snapshot.primary.usedFraction - previous.primary.usedFraction
            )
        } else {
            lastPrimaryDelta[accountID] = 0
        }
        lastSuccessAt[accountID] = snapshot.fetchedAt
        restored.remove(accountID)
        workHistory[accountID, default: WorkHistory()].record(snapshot)
        lastGood[accountID] = snapshot
        persistLastGood(accountID: accountID, snapshot: snapshot)
        let unique = projectionIdentity[accountID].map { identity in
            !projectionIdentity.contains { $0.key != accountID && $0.value == identity }
        } ?? false
        QuotaHistoryStore.shared.record(accountID: accountID, snapshot: snapshot, at: snapshot.fetchedAt,
            vendor: accountStore.accounts.first(where: { $0.id == accountID })?.vendorID, unique: unique)
        pushBurn(accountID: accountID, snapshot: snapshot)
        anchorProjection(accountID: accountID, snapshot: snapshot, now: now)
    }

    private func backgroundInterval(for account: Account, now: Date, screenLocked: Bool = false) -> TimeInterval {
        Self.backgroundInterval(
            spentSinceAnchor: projectionByAccount[account.id]?.spentSinceAnchor,
            lastPrimaryDelta: lastPrimaryDelta[account.id],
            windowResetAt: lastGood[account.id]?.primary.resetAt,
            screenLocked: screenLocked,
            networkFailures: networkFailureStreak[account.id] ?? 0,
            now: now
        )
    }

    // MARK: - Between-poll projection

    /// Vendors whose completed calls the collector records per account identity.
    /// Grok and Antigravity have folder scopes only — never project from those.
    #if ISLAND_PREVIEW
    nonisolated static let projectableVendors: Set<VendorID> = []
    #else
    nonisolated static let projectableVendors: Set<VendorID> = ["claude", "codex"]
    #endif

    /// A fresh API sample is the truth. Re-anchor on it and drop whatever we drew.
    private func anchorProjection(accountID: AccountID, snapshot: UsageSnapshot, now: Date) {
        guard let account = accountStore.accounts.first(where: { $0.id == accountID }),
              Self.projectableVendors.contains(account.vendorID)
        else { return }
        var projection = projectionByAccount[accountID] ?? UsageProjection()
        projection.anchor(
            fraction: snapshot.primary.usedFraction,
            resetAt: snapshot.primary.resetAt,
            at: now
        )
        projectionByAccount[accountID] = projection
    }

    /// Independent of spend projection: a completed call can move the needle
    /// even when the provider has not reported the next integer percent yet.
    private func refreshRecentCalls() async {
        guard started, !systemAsleep, !checkingCalls, !Self.projectableVendors.isEmpty else { return }
        let targets = accountStore.accounts.filter {
            Self.projectableVendors.contains($0.vendorID) && projectionByAccount[$0.id] != nil &&
                !generations.isHeld($0.id)
        }
        guard !targets.isEmpty else { return }
        checkingCalls = true
        defer { checkingCalls = false }
        let versions = targets.map { generations.current($0.id) }
        let cached = projectionIdentity
        let now = Date()
        let (signals, identities) = await Task.detached(priority: .utility) {
            // Normally all accounts share one indexed scan. During the first
            // three minutes of a login, exclude older rows before summing.
            let cutoff = now.addingTimeInterval(-180)
            var scans = [Date: [String: AccountUsageReader.Activity]]()
            var signals = [AccountID: AccountUsageReader.Activity]()
            var identities = [AccountID: String]()
            for account in targets {
                identities[account.id] = cached[account.id] ?? AccountUsageReader.identity(
                    provider: account.vendorID, home: CredentialStore.directoryURL(for: account.credentialRef))
                if let identity = identities[account.id] {
                    let start = max(cutoff, account.lastAuthenticatedAt ?? account.createdAt)
                    if scans[start] == nil {
                        scans[start] = AccountUsageReader.recentActivity(now: now, since: start)
                    }
                    signals[account.id] = scans[start]?[identity]
                    DashboardActivity.publishMatch(account: account, identity: identity)
                }
            }
            return (signals, identities)
        }.value
        guard started, !systemAsleep else { return }
        let live = Set(accountStore.accounts.map(\.id))
        var next = [AccountID: AccountUsageReader.Activity]()
        for (account, version) in zip(targets, versions) {
            let id = account.id
            guard generations.accepts(id, generation: version, live: live), !generations.isHeld(id),
                  let key = identities[id], projectionIdentity[id].map({ $0 == key }) ?? true else { continue }
            projectionIdentity[id] = key
            next[id] = signals[id]
        }
        if next != recentCalls || cached != projectionIdentity {
            recentCalls = next
            rebuildWidgets()
        }
    }

    /// Fit any pending rate, then extend each ring by the spend captured since its
    /// anchor. All SQLite work happens off the main actor.
    private func refreshProjections() async {
        guard !systemAsleep else { return }
        let targets = accountStore.accounts.filter {
            Self.projectableVendors.contains($0.vendorID) && projectionByAccount[$0.id] != nil
        }
        guard !targets.isEmpty else { return }

        let now = Date()
        var resolvedLogin = false
        var queries: [(id: AccountID, provider: VendorID, identity: String, learnFrom: Date?, anchorAt: Date)] = []
        for account in targets {
            guard let projection = projectionByAccount[account.id] else { continue }
            let identity: String
            if let cached = projectionIdentity[account.id] {
                identity = cached
            } else if let resolved = AccountUsageReader.identity(
                provider: account.vendorID,
                home: CredentialStore.directoryURL(for: account.credentialRef)
            ) {
                projectionIdentity[account.id] = resolved
                resolvedLogin = true
                identity = resolved
            } else {
                continue
            }
            queries.append((
                id: account.id,
                provider: account.vendorID,
                identity: identity,
                learnFrom: projection.pendingPreviousAt,
                anchorAt: projection.anchorAt
            ))
        }
        guard !queries.isEmpty else { return }

        typealias Read = (learn: Double?, since: Double?, anchorAt: Date, learnFrom: Date?)
        let reads = await Task.detached(priority: .utility) { () -> [AccountID: Read] in
            var out: [AccountID: Read] = [:]
            for query in queries {
                let learn = query.learnFrom.flatMap {
                    AccountUsageReader.capturedDollars(
                        provider: query.provider,
                        identity: query.identity,
                        from: $0,
                        to: query.anchorAt
                    )
                }
                let since = AccountUsageReader.capturedDollars(
                    provider: query.provider,
                    identity: query.identity,
                    from: query.anchorAt,
                    to: now
                )
                out[query.id] = (learn: learn, since: since, anchorAt: query.anchorAt, learnFrom: query.learnFrom)
            }
            return out
        }.value

        var changed = resolvedLogin
        for (id, read) in reads {
            guard var projection = projectionByAccount[id] else { continue }
            let before = projection.projected
            // A poll may have re-anchored during the await; then this read is stale.
            guard projection.applyRead(
                learn: read.learn,
                since: read.since,
                anchorAt: read.anchorAt,
                learnFrom: read.learnFrom,
                now: now
            ) else { continue }
            projectionByAccount[id] = projection
            if abs((projection.projected ?? 0) - (before ?? 0)) > 1e-6 { changed = true }
        }
        if changed { rebuildWidgets() }
    }

    // MARK: - View models

    /// Drop cooldown keys that have elapsed so the account can be scheduled again.
    /// Does **not** clear `lastError` — that waits for a successful fetch.
    private func expireCooldowns(now: Date) {
        for (id, until) in cooldownUntil where until <= now {
            cooldownUntil[id] = nil
        }
    }

    private func rebuildWidgets() {
        expireCooldowns(now: Date())
        let mode = preferences.displayMode
        let next = accountStore.accounts.map { account in
            makeViewModel(account: account, mode: mode)
        }
        // Every assignment re-renders SwiftUI observers; most ticks change nothing.
        if next != widgets { widgets = next }
        rebuildFetchStatuses()
    }

    private func rebuildFetchStatuses() {
        let now = Date()
        let statuses: [AccountFetchStatus] = accountStore.accounts.map { account in
            let attempt = lastFetchAt[account.id]
            let success = lastSuccessAt[account.id]
            let err = lastError[account.id]
            let cool = cooldownUntil[account.id]
            let outcome: AccountFetchStatus.Outcome
            if let cool, cool > now {
                if case .authRequired = err {
                    outcome = .failure(Self.caption(for: err, vendorID: account.vendorID) ?? String(localized: "needs sign-in"))
                } else if case .rateLimited = err {
                    outcome = .failure(String(localized: "cooling down"))
                } else if let err {
                    outcome = .failure(Self.caption(for: err, vendorID: account.vendorID) ?? String(localized: "waiting to retry"))
                } else {
                    outcome = .failure(String(localized: "cooling down"))
                }
            } else if attempt == nil {
                outcome = .never
            } else if let err {
                outcome = .failure(Self.caption(for: err, vendorID: account.vendorID) ?? String(localized: "waiting to retry"))
            } else {
                outcome = .success
            }

            let minPoll = TimeInterval(
                VendorRegistry.adapter(for: account.vendorID)?.minPollSeconds ?? 300
            )
            let interval = max(backgroundInterval(for: account, now: now), minPoll)
            let nextDue: Date?
            if let cool, cool > now {
                nextDue = cool
            } else if let attempt {
                nextDue = min(attempt.addingTimeInterval(interval), retryDueAt[account.id] ?? .distantFuture)
            } else {
                nextDue = now
            }

            return AccountFetchStatus(
                id: account.id,
                label: account.label,
                vendorID: account.vendorID,
                lastAttemptAt: attempt,
                lastSuccessAt: success,
                cooldownUntil: cool.flatMap { $0 > now ? $0 : nil },
                nextDueAt: nextDue,
                outcome: outcome
            )
        }
        if statuses != fetchStatuses { fetchStatuses = statuses }
        let budget = Self.estimateBudgetCaption(accounts: accountStore.accounts)
        if budget != budgetCaption { budgetCaption = budget }
    }

    /// Rough **worst case** for background traffic: every account burning at once.
    /// Idle accounts cost a fifteenth of this, and expand is extra, on demand.
    nonisolated static func estimateBudgetCaption(accounts: [Account]) -> String {
        guard !accounts.isEmpty else { return "" }
        var perHour = 0.0
        for account in accounts {
            let minPoll = Double(VendorRegistry.adapter(for: account.vendorID)?.minPollSeconds ?? 300)
            let interval = max(activePollSeconds, minPoll)
            let weight = account.vendorID == "grok" ? 1.15 : 1.0
            perHour += weight * (3600.0 / interval)
        }
        let n = Int(perHour.rounded(.up))
        return String(localized: "≤\(n) API calls/h all busy · 1m busy / 15m idle · \(accounts.count) acct")
    }

    private func makeViewModel(
        account: Account,
        mode: PreferencesStore.DisplayMode
    ) -> WidgetViewModel {
        let snap = lastGood[account.id]
        let usedPrimary = snap?.primary.usedFraction ?? 0
        let usedSecondary = snap?.secondary?.usedFraction
        let usedTertiary = snap?.tertiary?.usedFraction

        let primaryFraction = Self.displayFraction(used: usedPrimary, mode: mode)
        let secondaryFraction = usedSecondary.map {
            Self.displayFraction(used: $0, mode: mode)
        }
        let tertiaryFraction = usedTertiary.map {
            Self.displayFraction(used: $0, mode: mode)
        }

        let burn = burnByAccount[account.id]?.current
            ?? BurnRate(ratio: 0, sampleCount: 0)
        // lastGood is error-free only; errors live in lastError.
        let err = lastError[account.id]
        // No good sample → skeleton (not fake 0%), even when a soft error caption shows.
        let awaiting = snap == nil || snap?.primary.isReported == false
        let notice = lastNotice[account.id] ?? snap?.notice
        var burnSource = burnSourceByAccount[account.id] ?? .none
        let captured = recentCalls[account.id].flatMap { activity in
            activity.isRecent(at: Date()) && !generations.isHeld(account.id) && err != .parse(CodexAppServer.mismatch)
                ? activity : nil
        }
        if captured != nil { burnSource = burnSource == .api || burnSource == .both ? .both : .local }
        let service = VendorStatusStore.shared.snapshot(for: account.vendorID)
        let healthPair = AccountHealth.resolve(
            error: err,
            notice: awaiting ? nil : notice,
            awaitingFirst: awaiting,
            service: service,
            authCaption: Self.caption(for: err, vendorID: account.vendorID)
        )

        let shortCaption = Self.caption(for: err, vendorID: account.vendorID)
        let detail = Self.detailCaption(
            for: err,
            vendorID: account.vendorID,
            credentialRef: account.credentialRef
        ) ?? (awaiting ? nil : notice)
        let checkedAt = lastFetchAt[account.id]
        let successAt = lastSuccessAt[account.id]
        let cool = cooldownUntil[account.id]
        let retryAt = cool.flatMap { $0 > Date() ? $0 : nil }
        // Only extend a ring we actually have. A skeleton must stay a skeleton.
        let projected = (awaiting ? nil : projectionByAccount[account.id]?.projected)
            .map { Self.displayFraction(used: $0, mode: mode) }

        var widget = WidgetViewModel(
            usageSnapshot: snap,
            id: account.id,
            title: account.label,
            vendorID: account.vendorID,
            tint: Self.tint(for: account.vendorID),
            primaryFraction: awaiting ? 0 : primaryFraction,
            secondaryFraction: awaiting ? nil : secondaryFraction,
            tertiaryFraction: awaiting ? nil : tertiaryFraction,
            usedPrimaryFraction: usedPrimary,
            centerPercent: awaiting ? 0 : IslandGlance.percent(primaryFraction),
            burnRatio: awaiting ? 0 : max(burn.ratio, captured?.ratio ?? 0),
            burnSource: awaiting ? .none : burnSource,
            burnLongRatio: awaiting ? 0 : burn.longRatio,
            burnSampleAt: awaiting ? nil : burn.lastSampleAt,
            burnQuantized: awaiting ? false : burn.quantized,
            hoverWindows: awaiting
                ? [HoverWindowLine(label: "…", usage: String(localized: "waiting for first poll"), resetAt: nil)]
                : Self.hoverWindows(snapshot: snap, mode: mode),
            errorCaption: shortCaption,
            detailCaption: detail,
            noticeCaption: awaiting ? nil : notice,
            lastCheckedAt: checkedAt,
            lastSuccessAt: successAt,
            retryAt: retryAt,
            isAwaitingFirstSample: awaiting,
            health: healthPair.health,
            healthTooltip: healthPair.tooltip,
            projectedPrimaryFraction: projected,
            needsReauth: err == .authRequired || err?.unavailableReason == .needsLogin,
            workHistory: workHistory[account.id] ?? WorkHistory(),
            latestFailed: err != nil,
            restoredReading: restored.contains(account.id),
            identityMismatch: err == .parse(CodexAppServer.mismatch)
        )
        widget.recentCallAt = captured?.lastCall
        // Export only the verdict. A second registration of the same login
        // must not become a second work slot in a group.
        if let key = projectionIdentity[account.id] {
            let unique = !projectionIdentity.contains { $0.key != account.id && $0.value == key }
            widget.uniqueLogin = unique
            if unique { widget.verifiedCallAt = captured?.lastCall }
        }
        if !awaiting, !generations.isHeld(account.id), !widget.identityMismatch, !widget.needsReauth {
            widget.lastIncreaseAt = burnByAccount[account.id]?.lastIncreaseAt
            if let local = burnByAccount[account.id]?.lastLocalCallAt,
               (0..<180).contains(Date().timeIntervalSince(local)) {
                widget.recentCallAt = max(local, widget.recentCallAt ?? local)
            }
        }
        let checked = Date()
        widget.staleAtBuild = widget.readingIssue(at: checked, maxAge: WorkForecast.displayAge) != nil
        if widget.readingIssue(at: checked) != nil { widget.projectedPrimaryFraction = nil }
        return widget
    }
}
