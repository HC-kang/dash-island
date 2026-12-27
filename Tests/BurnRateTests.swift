import Foundation

enum BurnRateSuite {
    static func run() -> Int {
        print("BurnRate")
        var failures = 0
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        /// A reading `seconds` after `t0`; `tokens` are out of a 150k limit.
        func sample(_ used: Double, _ seconds: TimeInterval = 0, reset: Date? = nil, kind: UsageWindowKind = .fiveHour,
                    tokens: Int64? = nil, model: String? = nil) -> BurnSample {
            BurnSample(usedFraction: used, at: t0.addingTimeInterval(seconds), resetAt: reset, kind: kind,
                       usedTokens: tokens, limitTokens: tokens == nil ? nil : 150_000, model: model)
        }

        failures += check("ratio is 0 when only one sample / no prev") {
            let burn = BurnRate.compute(
                prev: nil,
                current: (usedFraction: 0.40, at: t0),
                resetAt: t0.addingTimeInterval(5 * 3600)
            )
            try assertEqual(burn.ratio, 0, accuracy: 1e-9)
            try assertEqual(Double(burn.sampleCount), 1, accuracy: 0)
        }

        failures += check("ratio is 1 when Δ matches cruise-to-reset") {
            let dt: TimeInterval = 3600
            let timeToReset: TimeInterval = 4 * 3600
            let t1 = t0.addingTimeInterval(dt)
            let resetAt = t1.addingTimeInterval(timeToReset)
            let u0 = 0.20
            let u1 = (u0 * timeToReset + dt) / (timeToReset + dt)

            let burn = BurnRate.compute(
                prev: (usedFraction: u0, at: t0),
                current: (usedFraction: u1, at: t1),
                resetAt: resetAt,
                kind: .fiveHour
            )
            try assertEqual(burn.ratio, 1.0, accuracy: 1e-9)
            try assertEqual(Double(burn.sampleCount), 2, accuracy: 0)
        }

        failures += check("5h empty bar: ~1.67% per 5m poll → cruise (ratio≈1)") {
            // User model: 5h / 5m = 60 ticks → ~1.667% per poll at even pace.
            let dt: TimeInterval = 5 * 60
            let du = dt / (5 * 3600) // 300/18000 = 1/60
            let r = BurnRate.instantRatio(prev: sample(0), current: sample(du, dt))
            try assertEqual(r, 1.0, accuracy: 1e-9)
        }

        failures += check("needleUnit: 0 → rest, 1 → cruise, ≥2 soft-cap redline") {
            try assertEqual(BurnRate.needleUnit(ratio: 0), 0.0, accuracy: 1e-12)
            try assertEqual(BurnRate.needleUnit(ratio: 1), 0.5, accuracy: 1e-12)
            try assertEqual(BurnRate.needleUnit(ratio: 2), 1.0, accuracy: 1e-12)
            try assertEqual(BurnRate.needleUnit(ratio: 3), 1.0, accuracy: 1e-12)
            try assertEqual(BurnRate.needleUnit(ratio: -1), 0.0, accuracy: 1e-12)
        }

        failures += check("negative usage delta yields ratio 0") {
            let t1 = t0.addingTimeInterval(3600)
            let burn = BurnRate.compute(
                prev: (usedFraction: 0.50, at: t0),
                current: (usedFraction: 0.40, at: t1),
                resetAt: t1.addingTimeInterval(4 * 3600)
            )
            try assertEqual(burn.ratio, 0, accuracy: 1e-9)
        }

        failures += check("flat usage is no-signal (nil), not forced rest") {
            let t1 = t0.addingTimeInterval(3600)
            let r = BurnRate.instantRatio(
                prev: sample(0.12, reset: t1.addingTimeInterval(4 * 3600)),
                current: sample(0.12, 3600, reset: t1.addingTimeInterval(4 * 3600))
            )
            try assertTrue(r == nil, "flat whole-percent should be nil signal")
        }

        failures += check("absolute counters detect tiny monthly burn") {
            // Live Grok: +8 units / 15s on 150k limit → strong ratio.
            let t1 = t0.addingTimeInterval(15)
            let reset = t1.addingTimeInterval(300 * 3600)
            let r = BurnRate.instantRatio(
                prev: sample(29_176.0 / 150_000.0, reset: reset, kind: .monthly, tokens: 29_176),
                current: sample(29_184.0 / 150_000.0, 15, reset: reset, kind: .monthly, tokens: 29_184)
            )
            try assertTrue((r ?? 0) > 1.0, "active monthly burn should exceed cruise, got \(String(describing: r))")
        }

        func preferred(_ primary: WindowUsage, _ secondary: WindowUsage? = nil) -> WindowUsage {
            UsageSnapshot(primary: primary, secondary: secondary, fetchedAt: Date()).preferredBurnWindow
        }

        failures += check("preferredBurnWindow: 5h beats weekly and monthly") {
            let window = preferred(WindowUsage(usedFraction: 0.26, kind: .fiveHour), WindowUsage(usedFraction: 0.02, kind: .weekly))
            try assertEqual(window.kind, UsageWindowKind.fiveHour)
            try assertEqual(window.usedFraction, 0.26, accuracy: 1e-9)
        }

        failures += check("preferredBurnWindow: weekly when no 5h") {
            let window = preferred(WindowUsage(usedFraction: 0.12, kind: .weekly), WindowUsage(usedFraction: 0.40, kind: .monthly))
            try assertEqual(window.kind, UsageWindowKind.weekly)
        }

        failures += check("preferredBurnWindow: Grok weekly beats monthly absolute") {
            // Grok primary is weekly credits; monthly secondary may have finer
            // counters but burn must follow weekly (user rule).
            let window = preferred(
                WindowUsage(usedFraction: 0.12, kind: .weekly),
                WindowUsage(usedFraction: 0.19, usedTokens: 28_892, limitTokens: 150_000, kind: .monthly)
            )
            try assertEqual(window.kind, UsageWindowKind.weekly)
            try assertEqual(window.usedFraction, 0.12, accuracy: 1e-9)
        }

        failures += check("preferredBurnWindow: monthly when only monthly") {
            try assertEqual(preferred(WindowUsage(usedFraction: 0.33, kind: .monthly)).kind, UsageWindowKind.monthly)
        }

        failures += check("weekly cruise is 1/7d not 1/5h") {
            let dt: TimeInterval = 5 * 60
            // +1% of weekly limit in 5 minutes is a massive burn vs even weekly pace.
            let r = BurnRate.instantRatio(prev: sample(0.05, kind: .weekly), current: sample(0.06, dt, kind: .weekly))
            // du/dt / (1/W) = 0.01/300 * 604800 = 20.16
            try assertEqual(r, 0.01 / dt * (7 * 24 * 3600), accuracy: 1e-6)
        }

        failures += check("5h +1% over 5m is ~0.6 cruise (not dead)") {
            let dt: TimeInterval = 5 * 60
            let r = BurnRate.instantRatio(prev: sample(0.26), current: sample(0.27, dt))
            // 0.01/300 / (1/18000) = 0.6
            try assertEqual(r, 0.6, accuracy: 1e-9)
        }

        failures += check("coarse +1% uses previous sample (not 15m dilute)") {
            var sm = BurnSmoother()
            let reset = t0.addingTimeInterval(4 * 3600)
            _ = sm.push(sample(0.26, reset: reset))
            // Flat samples every 3 min would previously pick a 15m-old baseline.
            _ = sm.push(sample(0.26, 180, reset: reset))
            _ = sm.push(sample(0.26, 360, reset: reset))
            let b = sm.push(sample(0.27, 540, reset: reset))
            try assertTrue(b.ratio > 0.4, "integer tick vs previous sample should seed, got \(b.ratio)")
        }

        failures += check("switching the leading model never looks like a usage increase") {
            let reset = t0.addingTimeInterval(3600)
            var s = BurnSmoother()
            _ = s.push(sample(0.2, reset: reset, kind: .weekly, model: "A"))
            _ = s.push(sample(0.8, 30, reset: reset, kind: .weekly, model: "B"))
            try assertTrue(s.lastIncreaseAt == nil && s.current.ratio == 0)
            _ = s.push(sample(0.9, 60, reset: reset, kind: .weekly, model: "B"))
            try assertEqual(s.lastIncreaseAt, t0.addingTimeInterval(60))
        }
        failures += check("a flat poll cannot extend an activity highlight from an older baseline") {
            var s = BurnSmoother()
            _ = s.push(sample(0.20, kind: .weekly))
            try assertTrue(s.lastIncreaseAt == nil)
            _ = s.push(sample(0.21, 15, kind: .weekly))
            _ = s.push(sample(0.21, 200, kind: .weekly))
            try assertEqual(s.lastIncreaseAt, t0.addingTimeInterval(15))
            try assertEqual(DialActivity.signal(call: nil, increase: s.lastIncreaseAt, at: t0.addingTimeInterval(200)), .quiet)
            _ = s.push(sample(0, 215, kind: .weekly))
            try assertTrue(s.lastIncreaseAt == nil)
        }
        failures += check("a logged call keeps its real timestamp across repeated reads and clears on reset") {
            var s = BurnSmoother()
            _ = s.noteLiveActivity(ratio: 1, at: t0.addingTimeInterval(130), lastCall: t0)
            try assertEqual(s.lastLocalCallAt, t0)
            s.reset()
            try assertTrue(s.lastLocalCallAt == nil)
        }
        failures += check("noteLiveActivity seeds needle without API delta") {
            var sm = BurnSmoother()
            let b = sm.noteLiveActivity(ratio: 1.2, at: t0)
            try assertEqual(b.ratio, 1.2, accuracy: 1e-9)
        }

        failures += check("ewmaAlpha grows with dt toward 1") {
            let aShort = BurnRate.ewmaAlpha(dt: 60, tau: 45 * 60)
            let aLong = BurnRate.ewmaAlpha(dt: 45 * 60, tau: 45 * 60)
            try assertTrue(aShort < aLong)
            try assertTrue(aShort > 0 && aShort < 1)
            // One full τ: α = 1 − e⁻¹ ≈ 0.632
            try assertEqual(aLong, 1 - exp(-1), accuracy: 1e-9)
        }

        failures += check("ewmaStep seeds then damps a spike") {
            let t = 5 * 60.0 // 5 min poll
            let s0 = BurnRate.ewmaStep(previous: nil, instant: 1.0, dt: t)
            try assertEqual(s0, 1.0, accuracy: 1e-12)
            // Spike to 4, but τ=45m so one 5m step only moves a little.
            let s1 = BurnRate.ewmaStep(previous: s0, instant: 4.0, dt: t, tau: 45 * 60)
            try assertTrue(s1 > s0 && s1 < 2.0, "spike should be heavily damped, got \(s1)")
        }

        failures += check("BurnSmoother absolute path holds on flat (no drop to 0)") {
            var sm = BurnSmoother()
            let reset = t0.addingTimeInterval(300 * 3600)
            _ = sm.push(sample(0.19, reset: reset, kind: .monthly, tokens: 28_500))
            let b1 = sm.push(sample(0.1905, 60, reset: reset, kind: .monthly, tokens: 28_575))
            try assertTrue(b1.ratio > 0.5, "should seed from absolute Δ, got \(b1.ratio)")

            // Flat poll 60s later — must HOLD, not slam to 0.
            let held = b1.ratio
            let b2 = sm.push(sample(0.1905, 120, reset: reset, kind: .monthly, tokens: 28_575))
            try assertEqual(b2.ratio, held, accuracy: 1e-6)

            // Coarse weekly sample with different reset must not wipe absolute history.
            let weekReset = t0.addingTimeInterval(7 * 24 * 3600)
            let b3 = sm.push(sample(0.12, 130, reset: weekReset, kind: .weekly))
            try assertEqual(b3.ratio, held, accuracy: 1e-6)
            try assertTrue(sm.samples.contains(where: \.hasAbsoluteCounters))
        }

        failures += check("dual EWMA: short reacts faster than long") {
            var s = BurnSmoother()
            // Absolute reset epoch must stay stable (API resets_at), not now+remaining.
            let reset = t0.addingTimeInterval(5 * 3600)
            _ = s.push(sample(0.10, reset: reset))
            // Spike: +2% in 60s.
            _ = s.push(sample(0.12, 60, reset: reset))
            let afterSpike = s.current
            try assertTrue(afterSpike.ratio + 1e-9 >= afterSpike.longRatio, "short should be ≥ long after spike")
            try assertTrue(afterSpike.sampleCount >= 2, "keeps samples")
            try assertTrue(afterSpike.quantized, "percent-only samples are quantized")
        }

        failures += check("quant jump over long gap inflates short needle") {
            var s = BurnSmoother()
            let reset = t0.addingTimeInterval(4 * 3600)
            _ = s.push(sample(0.20, reset: reset))
            // +1% after 15 minutes idle — without quantBurstCap short would look dead.
            let r = s.push(sample(0.21, 15 * 60, reset: reset))
            try assertTrue(r.ratio > 0.3, "quant burst should still move short needle, got \(r.ratio)")
        }

        failures += check("steady cruise over 15m polls reads near cruise, not redline") {
            var s = BurnSmoother()
            var r = BurnRate(ratio: 0, sampleCount: 0)
            // 5h cruise = 5% per 15 min, integer-% API.
            for i in 0...3 {
                r = s.push(sample(0.10 + 0.05 * Double(i), Double(i) * 15 * 60))
            }
            try assertTrue(r.ratio > 0.9 && r.ratio < 1.6, "cruise should read ~1, got \(r.ratio)")
        }

        failures += check("BurnSmoother resets on large absolute drop") {
            var sm = BurnSmoother()
            let reset = t0.addingTimeInterval(300 * 3600)
            _ = sm.push(sample(0.5, reset: reset, kind: .monthly, tokens: 75_000))
            _ = sm.push(sample(0.51, 60, reset: reset, kind: .monthly, tokens: 76_500))
            try assertTrue(sm.current.ratio > 0)

            // New month: used collapses.
            let b = sm.push(sample(0.01, 120, reset: reset.addingTimeInterval(30 * 24 * 3600), kind: .monthly, tokens: 1_500))
            try assertEqual(b.ratio, 0, accuracy: 1e-9)
            try assertEqual(Double(sm.samples.count), 1, accuracy: 0)
        }

        return failures
    }
}
