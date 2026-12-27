import Foundation

enum OrchestratorDueSuite {
    static func run() -> Int {
        print("UsageOrchestrator.due")
        var failures = 0

        failures += check("dashboard polls only the visible vendor/account pairs and keeps fresh accounts idle") {
            let now = Date()
            let a = Account.fixture("A", vendor: "codex", createdAt: now)
            let b = Account.fixture("A", vendor: "claude", index: 1, createdAt: now)
            let scope: Set<String> = ["codex/" + a.id.short, "grok/" + b.id.short]
            func targets(_ elapsed: Double, manual: Bool, accounts: [Account]) -> Set<AccountID> {
                UsageOrchestrator.dashboardTargets(accounts, scope: scope, attempts: [a.id: now.addingTimeInterval(-elapsed)],
                                                   now: now, manual: manual)
            }
            try assertTrue(targets(269, manual: false, accounts: [a,b]).isEmpty)
            try assertEqual(targets(270, manual: false, accounts: [a,b]), [a.id])
            try assertEqual(targets(0, manual: true, accounts: [a,b]), [a.id])
            try assertTrue(targets(600, manual: true, accounts: [a,a,b]).isEmpty)
            try assertTrue(UsageOrchestrator.dashboardTargets([a,b], scope: [], attempts: [:], now: now, manual: true).isEmpty)
        }
        failures += check("usage soft vs hard failure kinds") {
            let kinds: [(UsageError, UsageFailureKind)] = [
                (.rateLimited(retryAfter: nil), .soft), (.authRequired, .hard), (.network("timeout"), .soft),
                (.unavailable("access expired — token quiet (no refresh storm)"), .soft),
                (.unavailable("setup-token can’t read usage (no user:profile)"), .hard),
            ]
            for (error, kind) in kinds { try assertEqual(UsageSnapshotMerge.failureKind(error), kind) }
            let rings = UsageSnapshot(primary: WindowUsage(usedFraction: 0.4, kind: .fiveHour), fetchedAt: Date())
            try assertTrue(UsageSnapshotMerge.shouldRetainPreviousRings(previous: rings))
            try assertTrue(!UsageSnapshotMerge.shouldRetainPreviousRings(previous: nil))
        }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        /// Due `elapsed` seconds after a fetch at `t0`; nil is an account never fetched.
        func due(
            after elapsed: TimeInterval?, every interval: TimeInterval = 300, floor: TimeInterval = 300,
            tolerance: TimeInterval = 0, retryAfter: TimeInterval? = nil
        ) -> Bool {
            UsageOrchestrator.isDue(
                lastFetch: elapsed == nil ? nil : t0, now: t0.addingTimeInterval(elapsed ?? 0),
                userInterval: interval, minPoll: floor, tolerance: tolerance,
                retryAt: retryAfter.map(t0.addingTimeInterval)
            )
        }

        failures += check("never fetched is always due") {
            try assertTrue(due(after: nil), "nil lastFetch should be due")
        }

        failures += check("not due when elapsed < userInterval") {
            try assertTrue(!due(after: 299), "299s < 300s should skip")
        }

        failures += check("due when elapsed == userInterval") {
            try assertTrue(due(after: 300), "exactly 300s should be due")
        }

        failures += check("minPoll floors interval above userInterval") {
            // user wants 300s but adapter min is 900s; 500s elapsed → skip
            try assertTrue(!due(after: 500, floor: 900), "500s < max(300,900)=900 should skip")
            try assertTrue(due(after: 900, floor: 900), "900s >= max(300,900) should be due")
        }

        failures += check("userInterval floors when larger than minPoll") {
            // user 1800, min 300; elapsed 1000 → skip; 1800 → due
            try assertTrue(!due(after: 1000, every: 1800), "1000s < max(1800,300)=1800 should skip")
            try assertTrue(due(after: 1800, every: 1800), "1800s >= 1800 should be due")
        }

        failures += check("displayFraction used vs remaining") {
            try assertEqual(UsageOrchestrator.displayFraction(used: 0.25, mode: .used), 0.25, accuracy: 1e-12)
            try assertEqual(UsageOrchestrator.displayFraction(used: 0.25, mode: .remaining), 0.75, accuracy: 1e-12)
            try assertEqual(UsageOrchestrator.displayFraction(used: 1.5, mode: .used), 1.0, accuracy: 1e-12)
        }

        failures += check("formatTokens k/m compact") {
            try assertEqual(UsageOrchestrator.formatTokens(42), "42")
            try assertEqual(UsageOrchestrator.formatTokens(1_800), "1.8k")
            try assertEqual(UsageOrchestrator.formatTokens(10_000), "10k")
            try assertEqual(UsageOrchestrator.formatTokens(1_200_000), "1.2m")
        }

        failures += check("resetText compact 1d 5h style") {
            for (seconds, text) in [(1 * 86_400 + 5 * 3_600, "1d 5h"), (5 * 3_600 + 12 * 60, "5h 12m"), (42 * 60, "42m"), (-10, "now")] {
                try assertEqual(IslandGlance.resetText(t0.addingTimeInterval(Double(seconds)), now: t0), text)
            }
        }

        failures += check("idle 15m, busy 1m, and a busy account still clears its floor") {
            try assertEqual(UsageOrchestrator.backgroundPollSeconds, 15 * 60, accuracy: 0)
            try assertEqual(UsageOrchestrator.activePollSeconds, 60, accuracy: 0)
            // The vendor floor is the hard limit; the active interval never beats it.
            for (vendor, interval) in [("grok", 300.0), ("claude", 60.0)] {
                let floor = TimeInterval(VendorRegistry.adapter(for: vendor)?.minPollSeconds ?? 0)
                try assertEqual(max(UsageOrchestrator.activePollSeconds, floor), interval, accuracy: 0)
            }
        }

        failures += check("expand interval floors at 120s and respects minPoll") {
            try assertEqual(UsageOrchestrator.expandInterval(minPoll: 60), 120, accuracy: 0)
            try assertEqual(UsageOrchestrator.expandInterval(minPoll: 300), 300, accuracy: 0)
            try assertEqual(UsageOrchestrator.expandInterval(minPoll: 120), 120, accuracy: 0)
        }

        failures += check("budget caption states the busy worst case and the idle rate") {
            let cap = UsageOrchestrator.estimateBudgetCaption(accounts: [.fixture(vendor: "claude")])
            try assertTrue(cap.contains("15m idle"), "got \(cap)")
            // One Claude account at the 60s floor is 60 calls/h at worst.
            try assertTrue(cap.contains("≤60"), "got \(cap)")
        }

        failures += check("AccountHealth: ok / warn / error mapping") {
            func health(_ error: UsageError? = nil, notice: String? = nil, awaiting: Bool = false) -> AccountHealth {
                AccountHealth.resolve(error: error, notice: notice, awaitingFirst: awaiting).health
            }
            try assertEqual(health(), .ok)
            try assertEqual(health(awaiting: true), .warn)
            try assertEqual(health(.rateLimited(retryAfter: nil)), .warn)
            try assertEqual(health(.authRequired), .error)
            try assertEqual(health(notice: "token expires soon"), .warn)
        }

        failures += check("AccountHealth merges vendor service degradation") {
            let svc = VendorServiceSnapshot(
                level: .degraded,
                summary: "OpenAI: Partial System Degradation",
                fetchedAt: Date(),
                sourceURL: "https://status.openai.com"
            )
            let r = AccountHealth.resolve(
                error: nil,
                notice: nil,
                awaitingFirst: false,
                service: svc
            )
            try assertEqual(r.health, AccountHealth.warn)
            try assertTrue(r.tooltip.contains("OpenAI"), "got \(r.tooltip)")
        }

        failures += check("statuspage indicator mapping") {
            try assertEqual(VendorStatusStore.levelFromIndicator("none"), ServiceLevel.operational)
            try assertEqual(VendorStatusStore.levelFromIndicator("minor"), ServiceLevel.degraded)
            try assertEqual(VendorStatusStore.levelFromIndicator("major"), ServiceLevel.outage)
            try assertEqual(
                VendorStatusStore.levelFromComponentStatus("degraded_performance"),
                ServiceLevel.degraded
            )
        }

        failures += check("statuspage parse overall description") {
            let json = """
            {
              "status": { "indicator": "none", "description": "All Systems Operational" },
              "components": [
                { "name": "Claude API (api.anthropic.com)", "status": "operational" }
              ],
              "incidents": []
            }
            """
            let snap = VendorStatusStore.parseStatuspage(
                data: Data(json.utf8),
                vendorLabel: "Claude",
                preferredComponentNames: ["Claude API"],
                sourceURL: "https://status.claude.com"
            )
            try assertEqual(snap.level, ServiceLevel.operational)
            try assertTrue(snap.summary.contains("All Systems Operational"))
        }

        failures += check("rateLimitWait doubles from 15m; vendor Retry-After honoured") {
            func wait(_ streak: Int, retryAfter seconds: TimeInterval? = nil) -> TimeInterval {
                UsageOrchestrator.rateLimitWait(streak: streak, retryAfter: seconds.map(t0.addingTimeInterval), now: t0)
            }
            // First 429 costs 15m, not the old 2h blackout.
            try assertEqual(wait(1), 15 * 60, accuracy: 0.001)
            // Repeats double: 30m, 1h, 2h, 4h.
            try assertEqual(wait(2), 30 * 60, accuracy: 0.001)
            try assertEqual(wait(3), 3600, accuracy: 0.001)
            try assertEqual(wait(10), 6 * 3600, accuracy: 0.001)
            // A first 429 that names its own window is taken at face value, even
            // when that is shorter than the local floor.
            try assertEqual(wait(1, retryAfter: 90), 90, accuracy: 0.001)
            // Vendor Retry-After of 8h is authoritative and may exceed the 6h local cap.
            try assertEqual(wait(1, retryAfter: 8 * 3600), 8 * 3600, accuracy: 0.001)
            // Once we are in a streak the local backoff still wins over a short ask.
            try assertEqual(wait(4, retryAfter: 60), 2 * 3600, accuracy: 0.001)
        }

        /// Seconds until the next poll. `reset` counts from now.
        func cadence(
            spent: Double? = 0, delta: Double? = 0, reset: TimeInterval? = nil, locked: Bool = false, failures: Int = 0
        ) -> TimeInterval {
            UsageOrchestrator.backgroundInterval(
                spentSinceAnchor: spent, lastPrimaryDelta: delta, windowResetAt: reset.map(t0.addingTimeInterval),
                screenLocked: locked, networkFailures: failures, now: t0
            )
        }
        let fast = UsageOrchestrator.activePollSeconds
        let slow = UsageOrchestrator.backgroundPollSeconds

        failures += check("cadence follows activity, not the clock") {
            // Nothing known, nothing moving → idle.
            try assertEqual(cadence(spent: nil, delta: nil), slow, accuracy: 0)
            // Captured calls since the last sample → busy.
            try assertEqual(cadence(spent: 0.02), fast, accuracy: 0)
            // No telemetry at all, but the API jumped → still busy.
            try assertEqual(cadence(delta: 0.02), fast, accuracy: 0)
            // A sub-threshold step is noise, not activity.
            try assertEqual(cadence(delta: 0.001), slow, accuracy: 0)
            // Just after a rollover we look again, so a full ring does not linger.
            try assertEqual(cadence(reset: -30), fast, accuracy: 0)
            // Well past the rollover, an idle account is idle again.
            try assertEqual(cadence(reset: -UsageOrchestrator.postResetGrace - 60), slow, accuracy: 0)
            // A rollover still ahead of us changes nothing.
            try assertEqual(cadence(reset: 600), slow, accuracy: 0)
            // A locked screen slows an idle account further …
            try assertEqual(cadence(locked: true), max(slow, UsageOrchestrator.inactivePollFloor), accuracy: 0)
            // … but never a burning one. Long agent runs happen while away.
            try assertEqual(cadence(spent: 0.05, locked: true), fast, accuracy: 0)
        }

        failures += check("active cadence holds 60s on the fixed 20s tick grid") {
            // Ticks come from a repeating timer: a fixed grid plus run-loop jitter,
            // not "lastFetch + k·tick" as the test above assumes. The fetch starts
            // a little after its tick when earlier accounts hold both slots.
            let tick = UsageOrchestrator.schedulerTickSeconds
            let interval = UsageOrchestrator.activePollSeconds
            let origin = Date(timeIntervalSince1970: 1_700_000_000)
            let jitter: [TimeInterval] = [0.004, 0.2, 0.01, 0.35, 0.0, 0.12, 0.3, 0.05]
            let startLag: [TimeInterval] = [0.4, 2.5, 0, 4, 1]
            var lastFetch: Date?
            var fires: [Date] = []
            for k in 0..<60 {
                let now = origin.addingTimeInterval(tick * Double(k) + jitter[k % jitter.count])
                if UsageOrchestrator.isDue(
                    lastFetch: lastFetch,
                    now: now,
                    userInterval: interval,
                    minPoll: 60,
                    tolerance: UsageOrchestrator.dueTolerance
                ) {
                    fires.append(now)
                    lastFetch = now.addingTimeInterval(startLag[fires.count % startLag.count])
                }
            }
            try assertTrue(fires.count >= 19, "got \(fires.count) fires in 20 min")
            for (a, b) in zip(fires, fires.dropFirst()) {
                try assertEqual(b.timeIntervalSince(a), interval, accuracy: 1)
            }
        }

        failures += check("due tolerance never pulls a poll a whole tick early") {
            let tol = UsageOrchestrator.dueTolerance
            try assertTrue(tol > 0 && tol < UsageOrchestrator.schedulerTickSeconds)
            try assertTrue(!due(after: 60 - UsageOrchestrator.schedulerTickSeconds, every: 60, floor: 60, tolerance: tol))
            try assertTrue(due(after: 60 - tol, every: 60, floor: 60, tolerance: tol))
        }

        failures += check("a soft retry time makes an idle account due before its 15m interval") {
            // "refresh pending" until a CLI ping lands (~60s): cooldown ends then,
            // and the idle interval must not add another 15 minutes.
            let tol = UsageOrchestrator.dueTolerance
            try assertTrue(!due(after: 60, every: slow, floor: 60, tolerance: tol, retryAfter: 65), "not before the retry time")
            try assertTrue(due(after: 80, every: slow, floor: 60, tolerance: tol, retryAfter: 65), "due once the retry time passed")
            // The vendor floor still holds.
            try assertTrue(!due(after: 30, every: slow, floor: 60, retryAfter: 20), "minPoll is still the floor")
        }

        failures += check("network errors retry on a short backoff, capped below idle") {
            for (streak, seconds) in [(1, 60.0), (2, 120), (3, 240), (4, 480), (40, 480)] {
                try assertEqual(UsageOrchestrator.transientRetryWait(streak: streak), seconds, accuracy: 0)
            }
            try assertTrue(UsageOrchestrator.transientRetryWait(streak: 40) < slow)
            // An idle account that just lost the network looks again in 1m, not 15m …
            try assertEqual(cadence(spent: nil, delta: nil, failures: 1), 60, accuracy: 0)
            // … also behind a locked screen (a wake with Wi-Fi still joining) …
            try assertEqual(cadence(locked: true, failures: 1), 60, accuracy: 0)
            // … and a long outage backs a busy account off instead of hammering.
            try assertEqual(cadence(spent: 0.5, delta: 0.03, failures: 3), 240, accuracy: 0)
            // No failures: unchanged cadence.
            try assertEqual(cadence(spent: nil, delta: nil), slow, accuracy: 0)
        }

        failures += check("scheduler ticks far below the poll interval") {
            // A tick equal to the interval skipped every other slot, because the
            // lastFetch stamp lands after the HTTP round trip.
            // Must beat the *shortest* interval, not just the idle one.
            try assertTrue(
                UsageOrchestrator.schedulerTickSeconds < UsageOrchestrator.activePollSeconds
            )
            try assertTrue(
                UsageOrchestrator.schedulerTickSeconds < UsageOrchestrator.backgroundPollSeconds
            )
            let tick = UsageOrchestrator.schedulerTickSeconds
            let interval = UsageOrchestrator.activePollSeconds
            let minPoll: TimeInterval = 60
            // Walk real ticks: a 0.4s fetch must not push the account a whole slot.
            var lastFetch = Date(timeIntervalSince1970: 1_700_000_000)
            var fired = 0
            for step in 1...Int(interval * 2 / tick) {
                let now = lastFetch.addingTimeInterval(tick * Double(step))
                if UsageOrchestrator.isDue(
                    lastFetch: lastFetch,
                    now: now,
                    userInterval: interval,
                    minPoll: minPoll
                ) {
                    fired += 1
                    lastFetch = now.addingTimeInterval(0.4)
                    break
                }
            }
            try assertEqual(fired, 1)
        }

        failures += check("freshness line shows age and marks an estimate") {
            func line(_ age: TimeInterval?, projected: Double? = nil) -> String? {
                UsageOrchestrator.formatFreshnessLine(
                    lastSuccessAt: age.map { t0.addingTimeInterval(-$0) }, projectedFraction: projected, now: t0
                )
            }
            try assertEqual(line(180), "checked 3m ago")
            try assertEqual(line(60, projected: 0.86), "checked 1m ago · ≈86% est. from local calls")
            try assertTrue(line(nil, projected: 0.5) == nil)
        }

        failures += check("xAI RSS treats resolved items as operational") {
            let xml = """
            <rss><channel>
            <item>
              <title>Something broke</title>
              <description><![CDATA[<h3>Status: RESOLVED</h3>]]></description>
              <category>resolved</category>
            </item>
            </channel></rss>
            """
            let snap = VendorStatusStore.parseXAIRSS(xml: xml)
            try assertEqual(snap.level, ServiceLevel.operational)
        }

        return failures
    }
}
