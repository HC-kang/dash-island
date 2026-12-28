import Foundation

enum UsageProjectionSuite {
    static func run() -> Int {
        print("UsageProjection")
        var failures = 0
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let reset = t0.addingTimeInterval(4 * 3600)
        /// Two samples five minutes apart. `dollars` is the spend that explains the move.
        func projection(_ first: Double = 0.10, _ second: Double = 0.20, dollars: Double? = 5) -> UsageProjection {
            var p = UsageProjection()
            p.anchor(fraction: first, resetAt: reset, at: t0)
            p.anchor(fraction: second, resetAt: reset, at: t0.addingTimeInterval(300))
            if let dollars { p.learn(dollarsBetween: dollars) }
            return p
        }

        failures += check("no rate until two samples move the window enough") {
            var p = UsageProjection()
            p.anchor(fraction: 0.10, resetAt: reset, at: t0)
            // Nothing to fit from the first sample.
            p.learn(dollarsBetween: 4.0)
            try assertTrue(p.rate == nil)
            try assertTrue(p.projectedFraction(spentSinceAnchor: 9.0, now: t0) == nil)

            // A 1% step is one quantum of API noise — refuse to divide by it.
            p.anchor(fraction: 0.11, resetAt: reset, at: t0.addingTimeInterval(120))
            p.learn(dollarsBetween: 2.0)
            try assertTrue(p.rate == nil)
            // The second step says enough, even though no single step was larger.
            p.anchor(fraction: 0.12, resetAt: reset, at: t0.addingTimeInterval(240))
            p.learn(dollarsBetween: 2.0)
            try assertEqual(p.rate, 0.005, accuracy: 1e-9)
        }

        /// Burns $1 a minute at a real rate of 0.0023/$ and samples whole percents every `minutes`.
        func burned(every minutes: Int, for total: Int) -> UsageProjection {
            var p = UsageProjection()
            for minute in stride(from: 0, through: total, by: minutes) {
                let used = 0.10 + 0.0023 * Double(minute)
                p.anchor(fraction: (used * 100).rounded(.down) / 100, resetAt: t0.addingTimeInterval(7 * 86_400),
                         at: t0.addingTimeInterval(Double(minute) * 60))
                p.learn(dollarsBetween: Double(minutes))
            }
            return p
        }

        failures += check("polls that end on the same whole percent count, however often we ask") {
            // At one or two minutes no poll ever sees two points, at fifteen most see three or four.
            for minutes in [1, 2, 5, 15] {
                try assertEqual(burned(every: minutes, for: 300).rate, 0.0023, accuracy: 0.0023 * 0.1)
            }
        }

        failures += check("a burst does not set the rate for the quiet polls around it") {
            var p = burned(every: 1, for: 120)
            // One poll jumps three points for the same dollar, then the account goes on as before.
            p.anchor(fraction: p.anchorFraction + 0.03, resetAt: p.windowResetAt, at: p.anchorAt.addingTimeInterval(60))
            p.learn(dollarsBetween: 1)
            try assertTrue((p.rate ?? 1) < 0.0023 * 2, "\(p.rate ?? 0)")
        }

        failures += check("a poll that says nothing about a call teaches nothing") {
            let known = projection()                                  // 0.02/$
            // Movement without a captured call, a reset that kept its time, spend while the window is full.
            for (from, to, dollars) in [(0.20, 0.35, 0.0), (0.20, 0.0, 5.0), (1.0, 1.0, 5.0)] {
                var p = known
                p.anchor(fraction: from, resetAt: reset, at: t0.addingTimeInterval(600))
                p.anchor(fraction: to, resetAt: reset, at: t0.addingTimeInterval(900))
                p.learn(dollarsBetween: dollars)
                try assertEqual(p.rate, 0.02, accuracy: 1e-9)
            }
        }

        failures += check("rate fits from a real move and projects forward") {
            let p = projection()                    // 10 points over $5 → 0.02/$
            try assertEqual(p.rate, 0.02, accuracy: 1e-9)

            let at = t0.addingTimeInterval(400)
            try assertEqual(
                p.projectedFraction(spentSinceAnchor: 2.5, now: at),
                0.25,
                accuracy: 1e-9
            )
        }

        failures += check("projection only adds, and only above the noise floor") {
            let p = projection()
            let at = t0.addingTimeInterval(400)
            // No spend, or spend too small to see, draws nothing.
            try assertTrue(p.projectedFraction(spentSinceAnchor: 0, now: at) == nil)
            try assertTrue(p.projectedFraction(spentSinceAnchor: -3, now: at) == nil)
            try assertTrue(p.projectedFraction(spentSinceAnchor: 0.1, now: at) == nil)
            // It can never land below its own anchor.
            let value = p.projectedFraction(spentSinceAnchor: 1.0, now: at) ?? 0
            try assertTrue(value > p.anchorFraction)
        }

        failures += check("a wrong rate cannot run the ring away") {
            let p = projection()
            let at = t0.addingTimeInterval(400)
            try assertEqual(
                p.projectedFraction(spentSinceAnchor: 10_000, now: at),
                0.20 + UsageProjection.maxProjectedGain,
                accuracy: 1e-9
            )
        }

        failures += check("a fresh API sample replaces whatever we drew") {
            var p = projection()
            p.projected = 0.24
            p.anchor(fraction: 0.31, resetAt: reset, at: t0.addingTimeInterval(600))
            try assertTrue(p.projected == nil)
            try assertEqual(p.anchorFraction, 0.31, accuracy: 1e-9)
        }

        failures += check("window reset drops the anchor and the learned rate") {
            var p = projection()
            try assertTrue(p.rate != nil)

            let nextWindow = reset.addingTimeInterval(5 * 3600)
            p.anchor(fraction: 0.02, resetAt: nextWindow, at: reset.addingTimeInterval(60))
            try assertTrue(p.rate == nil)
            // Nothing to fit across a window boundary.
            p.learn(dollarsBetween: 9.0)
            try assertTrue(p.rate == nil)
        }

        /// Learns 0.02/$ from three samples. The reset of the second moved by `shift`.
        func moved(_ shift: TimeInterval, _ vendor: VendorID, _ label: String) -> UsageProjection {
            var p = UsageProjection()
            for (i, used) in [0.10, 0.20, 0.21].enumerated() {
                p.anchor(fraction: used, resetAt: reset.addingTimeInterval(i == 1 ? shift : 0),
                         at: t0.addingTimeInterval(Double(i) * 300), vendor: vendor, label: label)
                p.learn(dollarsBetween: i == 1 ? 5 : 0.5)
            }
            return p
        }

        failures += check("a reset that moves by a second or two keeps the learned rate") {
            for (shift, vendor, label) in [(0.4, "claude", "5h"), (-1, "claude", "wk"), (1, "codex", "5h"), (-2, "codex", "wk")] {
                let p = moved(shift, vendor, label)
                try assertEqual(p.rate, 0.02, accuracy: 1e-9)
                try assertEqual(
                    p.projectedFraction(spentSinceAnchor: 2.5, now: t0.addingTimeInterval(700)), 0.26, accuracy: 1e-9
                )
            }
        }

        failures += check("a reset that moves further belongs to another window") {
            // An unused Codex session starts over on every poll, at least a minute later.
            for (shift, vendor, label) in [(1.5, "claude", "5h"), (2, "codex", "5h"), (3, "codex", "wk"), (60, "codex", "5h")] {
                try assertTrue(moved(shift, vendor, label).rate == nil, "\(vendor) \(label) \(shift)")
            }
        }

        failures += check("samples without a reset time stay in one window until one appears") {
            var p = UsageProjection()
            p.anchor(fraction: 0.10, resetAt: nil, at: t0)
            p.anchor(fraction: 0.20, resetAt: nil, at: t0.addingTimeInterval(300))
            p.learn(dollarsBetween: 5)
            try assertEqual(p.rate, 0.02, accuracy: 1e-9)
            p.anchor(fraction: 0.21, resetAt: reset, at: t0.addingTimeInterval(600))
            try assertTrue(p.rate == nil)
        }

        failures += check("an anchor past its own reset projects nothing") {
            let p = projection()
            try assertTrue(
                p.projectedFraction(spentSinceAnchor: 3, now: reset.addingTimeInterval(1)) == nil
            )
        }

        failures += check("a full window never projects further") {
            let p = projection(0.90, 1.0)
            try assertTrue(
                p.projectedFraction(spentSinceAnchor: 5, now: t0.addingTimeInterval(400)) == nil
            )
        }

        failures += check("an interval counts half once the window moved five more points") {
            var p = projection()                          // 10 points for $5
            p.anchor(fraction: 0.25, resetAt: reset, at: t0.addingTimeInterval(600))
            p.learn(dollarsBetween: 5)                    // 5 points for $5
            // Half of the first interval plus the second: 5 + 5 points for $2.50 + $5.
            try assertEqual(p.rate, 0.10 / 7.5, accuracy: 1e-9)
        }

        failures += check("a stale sample pair is not fitted") {
            var p = UsageProjection()
            p.anchor(fraction: 0.10, resetAt: reset, at: t0)
            p.anchor(
                fraction: 0.40,
                resetAt: reset,
                at: t0.addingTimeInterval(UsageProjection.maxLearnableGap + 60)
            )
            p.learn(dollarsBetween: 3.0)
            try assertTrue(p.rate == nil)
        }

        failures += check("a spend read taken before a re-anchor is dropped") {
            var p = projection(dollars: nil)
            // The SQLite read starts for this anchor and pending pair …
            let readAnchor = p.anchorAt
            let readLearnFrom = p.pendingPreviousAt
            // … and a poll lands a fresh API sample while it runs.
            p.anchor(fraction: 0.30, resetAt: reset, at: t0.addingTimeInterval(360))
            let applied = p.applyRead(
                learn: 5.0,
                since: 4.0,
                anchorAt: readAnchor,
                learnFrom: readLearnFrom,
                now: t0.addingTimeInterval(370)
            )
            try assertTrue(!applied)
            // Spend the new API value already counts is not added again, and the
            // new pending pair is not consumed with the old pair's dollars.
            try assertTrue(p.projected == nil)
            try assertEqual(p.spentSinceAnchor, 0, accuracy: 0)
            try assertTrue(p.rate == nil)
            try assertEqual(p.pendingPreviousAt, t0.addingTimeInterval(300))
        }

        failures += check("a spend read for the current anchor learns and projects") {
            var p = projection(dollars: nil)
            let applied = p.applyRead(
                learn: 5.0,
                since: 2.5,
                anchorAt: p.anchorAt,
                learnFrom: p.pendingPreviousAt,
                now: t0.addingTimeInterval(400)
            )
            try assertTrue(applied)
            try assertEqual(p.rate, 0.02, accuracy: 1e-9)
            try assertEqual(p.spentSinceAnchor, 2.5, accuracy: 1e-9)
            try assertEqual(p.projected, 0.25, accuracy: 1e-9)
        }

        failures += check("captured spend read is absent, not zero, without a database") {
            let missing = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("dash-island-projection-\(UUID().uuidString)")
            let value = AccountUsageReader.capturedDollars(
                provider: "claude",
                identity: "deadbeef",
                from: t0,
                to: t0.addingTimeInterval(300),
                directory: missing
            )
            // nil means "unknown" — the projection must not treat that as no spend.
            try assertTrue(value == nil)
        }

        return failures
    }
}

private extension UsageProjection {
    /// Checks that are not about the vendor's reset times sample a Claude session.
    mutating func anchor(fraction: Double, resetAt: Date?, at date: Date) {
        anchor(fraction: fraction, resetAt: resetAt, at: date, vendor: "claude", label: "5h")
    }
}
