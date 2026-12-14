import Foundation

/// Poll-path policy that is not part of the due/interval math.
enum PollingPathSuite {
    static func run() -> Int {
        print("PollingPath")
        var failures = 0
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        failures += check("CLI ping registry: one ping per folder, released on finish") {
            let registry = CLIPingRegistry()
            let end = t0.addingTimeInterval(60)
            let first = registry.reserve("a", until: end, now: t0)
            try assertTrue(first.started)
            try assertEqual(first.end, end)
            // A second poll joins the running ping instead of spawning another.
            let second = registry.reserve("a", until: end.addingTimeInterval(30), now: t0.addingTimeInterval(5))
            try assertTrue(!second.started)
            try assertEqual(second.end, end)
            try assertEqual(registry.runningUntil("a", now: t0.addingTimeInterval(5)), end)
            try assertTrue(registry.runningUntil("b", now: t0) == nil)
            registry.finish("a")
            try assertTrue(registry.runningUntil("a", now: t0.addingTimeInterval(5)) == nil)
        }

        failures += check("CLI ping registry: cancel stops the attached task and frees the slot") {
            let registry = CLIPingRegistry()
            let now = Date()
            _ = registry.reserve("dir", until: now.addingTimeInterval(60), now: now)
            let task = Task.detached { _ = try? await Task.sleep(nanoseconds: 5_000_000_000) }
            registry.attach("dir", task: task)
            registry.cancel("dir")
            try assertEqual(task.isCancelled, true)
            try assertEqual(registry.runningUntil("dir", now: now), nil)
        }
        failures += check("CLI ping registry: a ping past its budget no longer blocks") {
            let registry = CLIPingRegistry()
            let end = t0.addingTimeInterval(60)
            _ = registry.reserve("a", until: end, now: t0)
            try assertTrue(registry.runningUntil("a", now: end.addingTimeInterval(1)) == nil)
            try assertTrue(registry.reserve("a", until: end.addingTimeInterval(90), now: end.addingTimeInterval(1)).started)
        }

        failures += check("poll waits for a running CLI ping instead of reading the folder") {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("di-ping-\(UUID().uuidString)", isDirectory: true)
            try assertTrue(ClaudeAdapter.pingPendingSnapshot(configDir: dir, now: t0) == nil)
            let end = t0.addingTimeInterval(ClaudeAdapter.cliPingBudget)
            _ = ClaudeAdapter.cliPings.reserve(dir.path, until: end, now: t0)
            defer { ClaudeAdapter.cliPings.finish(dir.path) }
            guard let snap = ClaudeAdapter.pingPendingSnapshot(configDir: dir, now: t0.addingTimeInterval(10)) else {
                throw TestFailure(description: "expected a pending snapshot")
            }
            // Soft, no red caption, retry once the ping could have landed.
            try assertEqual(snap.error, UsageError.unavailable("refresh pending"))
            try assertEqual(snap.retryAt, end)
            try assertEqual(UsageSnapshotMerge.failureKind(snap.error!), UsageFailureKind.soft)
            try assertTrue(UsageOrchestrator.caption(for: snap.error, vendorID: "claude") == nil)
        }

        failures += check("poll generations: a result started before reauth or removal is dropped") {
            let a = UUID(), b = UUID()
            var gens = PollGenerations()
            let started = gens.current(a)
            try assertTrue(gens.accepts(a, generation: started, live: [a, b]))
            gens.bump(a)                                     // reauth / refresh(accountID:)
            try assertTrue(!gens.accepts(a, generation: started, live: [a, b]))
            try assertTrue(gens.accepts(a, generation: gens.current(a), live: [a, b]))
            // Other accounts keep their in-flight results.
            try assertTrue(gens.accepts(b, generation: 0, live: [a, b]))
            // A removed account never takes a result.
            try assertTrue(!gens.accepts(b, generation: 0, live: [a]))
            gens.prune(live: [b])
            try assertEqual(gens.current(a), 0)
        }

        failures += check("reauth hold: no poll result lands while the session files are moved aside") {
            let a = UUID(), b = UUID()
            var gens = PollGenerations()
            let before = gens.current(a)
            gens.hold(a)
            try assertTrue(gens.isHeld(a))
            try assertTrue(!gens.isHeld(b))
            // A fetch that started before the hold read the files the adapter moves.
            try assertTrue(!gens.accepts(a, generation: before, live: [a, b]))
            try assertTrue(!gens.accepts(a, generation: gens.current(a), live: [a, b]))
            try assertTrue(gens.accepts(b, generation: gens.current(b), live: [a, b]))
            // Overlapping reauths: the first one to end does not release the other.
            gens.hold(a)
            gens.release(a)
            try assertTrue(gens.isHeld(a))
            gens.release(a)
            try assertTrue(!gens.isHeld(a))
            try assertTrue(gens.accepts(a, generation: gens.current(a), live: [a, b]))
            gens.release(a)
            try assertTrue(!gens.isHeld(a), "an extra release is harmless")
        }

        failures += check("wake: an overdue timer fire means the Mac slept through it") {
            try assertTrue(!WakeScheduling.isOverdueFire(now: t0, expected: nil))
            // Run-loop jitter and a busy main thread cost seconds, not minutes.
            try assertTrue(!WakeScheduling.isOverdueFire(now: t0.addingTimeInterval(30), expected: t0))
            try assertTrue(!WakeScheduling.isOverdueFire(
                now: t0.addingTimeInterval(WakeScheduling.overdueSlack), expected: t0
            ))
            try assertTrue(WakeScheduling.isOverdueFire(
                now: t0.addingTimeInterval(WakeScheduling.overdueSlack + 1), expected: t0
            ))
        }

        failures += check("wake: polls wait out the 60s grace, a manual refresh does not") {
            let grace = t0.addingTimeInterval(WakeScheduling.graceDelay)
            try assertEqual(WakeScheduling.graceDelay, 60, accuracy: 0)
            try assertTrue(!WakeScheduling.holdsPoll(now: t0, graceUntil: nil, manual: false))
            try assertTrue(WakeScheduling.holdsPoll(now: t0.addingTimeInterval(5), graceUntil: grace, manual: false))
            try assertTrue(!WakeScheduling.holdsPoll(now: t0.addingTimeInterval(5), graceUntil: grace, manual: true))
            try assertTrue(!WakeScheduling.holdsPoll(now: grace, graceUntil: grace, manual: false))
        }

        failures += check("reauth drops last-good rings only for a proven identity change") {
            try assertTrue(UsageOrchestrator.reauthDropsLastGood(oldIdentity: "a", newIdentity: "b"))
            try assertTrue(!UsageOrchestrator.reauthDropsLastGood(oldIdentity: "a", newIdentity: "a"))
            // Unknown on either side: keep the rings, the forced poll replaces them.
            try assertTrue(!UsageOrchestrator.reauthDropsLastGood(oldIdentity: nil, newIdentity: "b"))
            try assertTrue(!UsageOrchestrator.reauthDropsLastGood(oldIdentity: "a", newIdentity: nil))
        }

        failures += check("a user poll that meets a running poll is queued, not dropped") {
            // Plain timer ticks just wait for the next tick.
            try assertTrue(UsageOrchestrator.queuedPoll(pending: nil, incoming: .background, forceActive: false) == nil)
            try assertEqual(UsageOrchestrator.queuedPoll(pending: .expand, incoming: .background, forceActive: false), .expand)
            // Launch / wake / account change / expand / refresh are queued.
            try assertEqual(UsageOrchestrator.queuedPoll(pending: nil, incoming: .background, forceActive: true), .background)
            try assertEqual(UsageOrchestrator.queuedPoll(pending: nil, incoming: .expand, forceActive: true), .expand)
            // The strongest request wins; one queued poll covers them all.
            try assertEqual(UsageOrchestrator.queuedPoll(pending: .expand, incoming: .force, forceActive: true), .force)
            try assertEqual(UsageOrchestrator.queuedPoll(pending: .force, incoming: .expand, forceActive: true), .force)
            try assertEqual(UsageOrchestrator.queuedPoll(pending: .expand, incoming: .background, forceActive: true), .expand)
        }

        return failures
    }

    /// Records how many jobs run at once.
    actor Gauge {
        private(set) var running = 0
        private(set) var peak = 0
        func enter() { running += 1; peak = max(peak, running) }
        private(set) var done = 0
        func leave() { running -= 1; done += 1 }
    }

    static func runAsync() async -> Int {
        var failures = 0

        // Item 0 is slow: it ends only after the other four (5 s cap). Fixed
        // pairs made items 2…4 wait for it; a sliding window keeps the other
        // slot busy and hands results over on arrival. A signal, not a fixed
        // sleep, so a slow CI runner cannot reorder the finishes.
        let gauge = Gauge()
        var started: [Int] = []
        var finished: [Int] = []
        await UsageOrchestrator.forEachBounded(
            Array(0..<5),
            limit: 2,
            start: { item -> Int? in
                started.append(item)
                return item
            },
            work: { item -> Int in
                await gauge.enter()
                if item == 0 {
                    for _ in 0..<500 where await gauge.done < 4 {
                        try? await Task.sleep(nanoseconds: 10_000_000)
                    }
                } else {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                await gauge.leave()
                return item
            },
            finish: { _, result in finished.append(result) }
        )
        let peak = await gauge.peak
        failures += check("bounded fetch: a slow account holds one slot, not the batch") {
            try assertEqual(started, [0, 1, 2, 3, 4])
            try assertEqual(peak, 2)
            try assertEqual(finished, [1, 2, 3, 4, 0])
        }

        // `start` returning nil skips the item without spending a slot.
        var ran: [Int] = []
        var offMain = false
        await UsageOrchestrator.forEachBounded(
            Array(0..<4),
            limit: 1,
            start: { item -> Int? in item % 2 == 0 ? item : nil },
            work: { item -> Int in item },
            finish: { _, result in
                ran.append(result)
                offMain = offMain || !Thread.isMainThread
            }
        )
        failures += check("watchdog: only an unanswered ping past the limit is a stall") {
            let limit = MainThreadWatchdog.limitNanos
            try assertTrue(!MainThreadWatchdog.isStalled(sentAt: nil, now: limit * 10))
            try assertTrue(!MainThreadWatchdog.isStalled(sentAt: 100, now: 100 + limit - 1))
            try assertTrue(MainThreadWatchdog.isStalled(sentAt: 100, now: 100 + limit))
        }
        failures += check("bounded fetch: finish runs on the main thread") {
            try assertTrue(!offMain, "finish ran off the main thread")
        }
        failures += check("bounded fetch: skipped items do not run") {
            try assertEqual(ran, [0, 2])
        }

        // The proactive refresh met a busy token host and started a CLI ping.
        // A second refresh now meets the gate that step closed (+15m) and set
        // the retry there; the ping lands within its budget.
        failures += await checkAsync("recovery waits for a running CLI ping instead of refreshing again") {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("di-ping-recover-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let expired = Int(Date().addingTimeInterval(-3600).timeIntervalSince1970 * 1000)
            try Data(#"{"claudeAiOauth":{"accessToken":"at-old","refreshToken":"rt","subscriptionType":"max","expiresAt":\#(expired)}}"#.utf8)
                .write(to: dir.appendingPathComponent(".credentials.json"))
            let end = Date().addingTimeInterval(ClaudeAdapter.cliPingBudget)
            // Registered ping: the refresh path can never spawn a real `claude`.
            _ = ClaudeAdapter.cliPings.reserve(dir.path, until: end)
            defer {
                ClaudeAdapter.cliPings.finish(dir.path)
                try? FileManager.default.removeItem(at: dir)
            }
            var failed = UsageSnapshot(
                primary: WindowUsage(usedFraction: 0, kind: .unknown),
                secondary: nil,
                plan: nil,
                fetchedAt: Date()
            )
            failed.error = .authRequired
            let snap = await StubHTTP.with(status: 500, body: "") {
                await ClaudeAdapter.refreshThenProbe(
                    configDir: dir,
                    ref: "test",
                    failedAccessToken: "at-old",
                    fallback: failed
                )
            }
            try assertEqual(StubHTTP.requestCount, 0)
            try assertEqual(snap.error, UsageError.unavailable("refresh pending"))
            try assertEqual(snap.retryAt, end)
        }

        return failures
    }
}
