import Foundation

enum WorkForecastSuite {
    static func run() async -> Int {
        print("WorkForecast")
        var f = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let short = now.addingTimeInterval(7200), week = now.addingTimeInterval(5 * 86400)
        func sample(_ minute: Int, _ a: Double, _ b: Double) -> UsageSnapshot {
            UsageSnapshot(primary: .init(usedFraction: a/100, resetAt: short, kind: .fiveHour),
                          secondary: .init(usedFraction: b/100, resetAt: week, kind: .weekly),
                          plan: nil, fetchedAt: now.addingTimeInterval(Double(minute)*60), error: nil,
                          ordinaryUsageAllowed: true)
        }
        let base = [sample(-20,75,58), sample(-10,80,59), sample(0,85,60)]
        func widget(_ series: [UsageSnapshot]) -> WidgetViewModel {
            var h = WorkHistory()
            for point in series { h.record(point) }
            return WidgetViewModel(usageSnapshot: series.last, id: UUID(), title: "Studio", vendorID: "codex",
                tint: .codex, primaryFraction: 0.85, secondaryFraction: 0.6, usedPrimaryFraction: 0.85,
                centerPercent: 85, burnRatio: 0, hoverWindows: [], errorCaption: nil,
                lastSuccessAt: series.last?.fetchedAt, isAwaitingFirstSample: false, workHistory: h, uniqueLogin: true)
        }
        func decide(_ series: [UsageSnapshot], _ duration: Int = 90) -> WorkForecast {
            widget(series).forecast(minutes: duration, now: now)
        }
        f += check("warning receipts distinguish acceptance, observation and opens even when callbacks race") {
            var r = WarningReceipt(id: "a", sent: now, early: true)
            r.record(.accepted)
            try assertTrue(r.state == .accepted && r.delivered == nil)
            r.record(.opened, delivery: now)
            r.record(.delivered, delivery: now.addingTimeInterval(2))
            r.record(.accepted)
            try assertTrue(r.state == .opened && r.delivered == now)
            try assertEqual(WarningReceipt.recent(Array(repeating: r, count: 40), now: now).count, 32)
            try assertTrue(WarningReceipt.recent([r], now: now.addingTimeInterval(604800)).isEmpty)
        }
        f += await MainActor.run {
            check("only anonymous risk receipts survive restart, with separate denial and failure states") {
                let name = "WarningHistoryTests-" + UUID().uuidString
                let defaults = UserDefaults(suiteName: name)!
                defer { defaults.removePersistentDomain(forName: name) }
                let history = WarningHistory(defaults: defaults)
                let id = UUID()
                var signal = PlanningSignal(target: id, key: "private-key", until: now, kind: .pass)
                history.begin("pass", signal: signal, widget: nil)
                try assertTrue(history.records.isEmpty)
                signal = PlanningSignal(target: id, key: "private-key", until: now, kind: .prepare,
                                        source: id, out: now, issued: now)
                history.begin("a", signal: signal, widget: nil, initial: .blocked)
                history.begin("b", signal: signal, widget: nil, initial: .blocked)
                history.begin("c", signal: signal, widget: nil, initial: .failed)
                history.begin("d", signal: signal, widget: nil)
                history.mark("d", .accepted)
                history.mark("unknown", .opened)
                let restored = WarningHistory(defaults: defaults)
                try assertEqual(restored.records.map(\.state), [.blocked,.failed,.accepted])
                let json = String(decoding: try JSONEncoder().encode(restored.records), as: UTF8.self)
                try assertTrue(!json.contains(id.uuidString) && !json.contains("private-key"))
            }
        }
        f += check("only a new full reading on the same login, window and plan qualifies after an alert") {
            var w = widget(base)
            w.verifiedCallAt = now
            let early = PlanningSignal.evaluate([w], book: DashboardBook(), now: now).first { $0.kind == .prepare }!
            let send = now.addingTimeInterval(5)
            func current(_ widgets: [WidgetViewModel], _ login: Date?) -> Bool {
                early.stillCurrent(in: widgets, book: DashboardBook(), now: send, login: { _ in login })
            }
            try assertTrue(current([w], now))
            try assertTrue(!current([w], send) && !current([w], nil) && !current([], now))
            var lost = w
            lost.verifiedCallAt = nil
            try assertTrue(!current([lost], now))
            let future = now.addingTimeInterval(900)
            func outcome(_ point: UsageSnapshot, login: Date = .distantPast) -> WarningWatch.Result {
                var watch = WarningWatch(early, widget: w, now: send)!
                var later = w
                later.usageSnapshot = point
                later.lastSuccessAt = point.fetchedAt
                return watch.observe(later, login: login, now: future)
            }
            let full = sample(15,100,60)
            try assertEqual(outcome(full), .full(future))
            try assertEqual(outcome(sample(15,98,100)), .waiting)
            try assertEqual(outcome(sample(15,15,60)), .stop)
            try assertEqual(outcome(full, login: future), .stop)
            try assertEqual(outcome(full, login: send), .stop)
            var change = full
            change.primary.cached = true
            try assertEqual(outcome(change), .stop)
            change = full
            change.primary.resetAt = week
            try assertEqual(outcome(change), .stop)
            change = full
            change.plan = "Plus"
            try assertEqual(outcome(change), .stop)
            try assertEqual(outcome(sample(0,100,60)), .waiting)
        }
        f += check("early warning needs sustained verified activity and preserves the 20-minute escalation") {
            var w = widget(base)
            func warning() -> PlanningSignal? {
                PlanningSignal.evaluate([w], book: DashboardBook(), now: now).first { $0.kind == .prepare }
            }
            try assertTrue(warning() == nil)
            w.verifiedCallAt = now
            guard let early = warning() else { try assertTrue(false); return }
            try assertTrue(ActiveQuotaRisk.detect(w, now: now)?.preparing == true)
            try assertEqual(early.out, now.addingTimeInterval(1800))
            try assertTrue(!early.message(at: now).contains(w.title))
            var urgent = widget([sample(-20,85,58),sample(-10,90,59),sample(0,95,60)])
            urgent.id = w.id
            let later = PlanningSignal.evaluate([urgent], book: DashboardBook(), now: now).first { $0.kind == .interruption }!
            try assertTrue(!later.suppressed(by: [early.key:short],now:now))
            try assertTrue(early.suppressed(by: [later.key:short],now:now))
            try assertTrue(early.suppressed(by: [early.key:short],now:now))
            try assertTrue(!early.suppressed(by: [early.key:week],now:now))
            w = widget([sample(-20,75,58),sample(-10,85,59),sample(0,85,60)])
            w.verifiedCallAt = now
            try assertTrue(warning() == nil)
            w = widget([sample(-20,65,58),sample(-10,70,59),sample(0,75,60)])
            w.verifiedCallAt = now
            try assertTrue(warning() == nil)
        }
        f += check("active quota risks require a recent verified call, not the Orca host selection or a local signal") {
            var w = widget([sample(-20,85,58),sample(-10,90,59),sample(0,95,60)])
            w.recentCallAt = now
            try assertTrue(ActiveQuotaRisk.detect(w, now: now) == nil)
            w.verifiedCallAt = now
            let risk = ActiveQuotaRisk.detect(w, now: now)
            try assertEqual(risk?.id, w.id)
            try assertEqual(risk?.window, "5h")
            try assertEqual(risk?.expires, now.addingTimeInterval(180))
            try assertTrue(ActiveQuotaRisk.detect(w, now: now.addingTimeInterval(180)) == nil)
            w.identityMismatch = true
            try assertTrue(ActiveQuotaRisk.detect(w, now: now) == nil)
            w.identityMismatch = false
            w.usageSnapshot?.primary.cached = true
            try assertTrue(ActiveQuotaRisk.detect(w, now: now) == nil)
        }
        f += check("active quota alerts tolerate small Claude reset jitter and reject real changes") {
            var values = [sample(-20,85,58),sample(-10,90,59),sample(0,95,60)]
            func risk() -> ActiveQuotaRisk? {
                var w = widget(values)
                w.verifiedCallAt = now
                w.vendorID = "claude"
                return ActiveQuotaRisk.detect(w, now: now)
            }
            values[1].primary.resetAt = short.addingTimeInterval(0.2)
            try assertTrue(risk() != nil)
            values[1].primary.resetAt = short.addingTimeInterval(600)
            try assertTrue(risk() == nil)
        }
        f += check("Claude weekly-only flows through availability, forecast, export and Fable scope") {
            let points = base.map { sample -> UsageSnapshot in
                var s = sample
                s.primary = sample.secondary!
                s.secondary = nil
                s.claudeWeeklyOnly = true
                s.tertiary = .init(usedFraction: 1, resetAt: week, kind: .weekly, labelOverride: "Fable")
                return s
            }
            var w = widget(points)
            w.vendorID = "claude"
            try assertTrue(!w.glanceAccount.unavailable)
            try assertEqual(w.forecast(minutes: 20, now: now).code, "room")
            try assertEqual(w.forecast(minutes: 20, now: now, model: "Fable").code, "full")
            let row = StatusExport.make(widgets: [w], now: now).accounts[0]
            try assertTrue(row.usesWeeklyQuotaOnly)
            try assertEqual(row.windows.map(\.label), ["wk", "Fable"])
            try assertEqual(row.dashboardState(label: "wk", current: true, now: now).0, .ready)
            try assertEqual(row.dashboardState(label: "Fable", current: true, now: now).0, .full)
            w.vendorID = "codex"
            try assertTrue(w.glanceAccount.unavailable)
            try assertEqual(w.forecast(minutes: 20, now: now), .hold(.missing))
        }
        f += check("task alerts route only to a verified same-folder backup and respect pass expiry") {
            var busy = widget([sample(-20,85,58),sample(-10,90,59),sample(0,95,60)])
            busy.usageSnapshot?.resetPasses = [ResetPass(scope: .all, count: 1, expiry: now.addingTimeInterval(3600))]
            busy.workHistory = WorkHistory()
            for s in [sample(-20,85,58),sample(-10,90,59),busy.usageSnapshot!] { busy.workHistory.record(s) }
            let spare = widget(base)
            var book = DashboardBook.demo(StatusExport.make(widgets: [busy,spare], now: now))
            let signals = PlanningSignal.evaluate([busy,spare], book: book, now: now)
            try assertTrue(signals.contains { $0.kind == .switchSoon && $0.target == spare.id })
            try assertTrue(signals.contains { $0.kind == .pass })
            book.profiles["codex/" + spare.id.short]?.folder = nil
            let isolated = PlanningSignal.evaluate([busy,spare], book: book, now: now)
            try assertTrue(isolated.contains { $0.kind == .interruption && $0.target == busy.id })
            try assertTrue(PlanningSignal.evaluate([busy,spare], book: book, now: now.addingTimeInterval(301)).isEmpty)
            try assertTrue(busy.readingIssue(at: now.addingTimeInterval(600), maxAge: WorkForecast.displayAge) == nil)
            try assertEqual(busy.readingIssue(at: now.addingTimeInterval(600)), .stale)
        }
        f += check("Warning chooses one current spare, revalidates on click and never exposes names in a notification") {
            var busy = widget([sample(-20,85,58),sample(-10,90,59),sample(0,95,60)])
            busy.verifiedCallAt = now
            var spare = widget(base)
            spare.title = "private@example.invalid"
            let book = DashboardBook.demo(StatusExport.make(widgets: [busy,spare], now: now))
            let signal = PlanningSignal.evaluate([busy,spare], book: book, now: now).first { $0.kind == .switchSoon }!
            func route() -> AccountID? { signal.destination(in: [busy, spare], book: book, now: now) }
            try assertEqual(route(), spare.id)
            try assertTrue(!signal.message(at: now).contains("private"))
            let risk = ActiveQuotaRisk.resolve([busy,spare], book: book, now: now).first!
            try assertEqual(risk.destination(at: now), spare.id)
            try assertEqual(risk.destination(at: now.addingTimeInterval(180)), busy.id)
            let brief = OrcaBrief.risk(risk, now: now)
            try assertTrue(!brief.tooltip.contains("private") && brief.tooltip.contains("***"))
            try assertEqual(signal.destination(in: [busy,spare], book: DashboardBook(), now: now), busy.id)
            try assertEqual(signal.destination(in: [busy,spare], book: book, now: now.addingTimeInterval(301)), busy.id)
            spare.verifiedCallAt = now
            try assertEqual(route(), busy.id)
            spare.verifiedCallAt = nil
            spare.lastIncreaseAt = now
            try assertEqual(route(), busy.id)
            spare.lastIncreaseAt = nil
            spare.uniqueLogin = false
            try assertEqual(route(), busy.id)
            spare.uniqueLogin = true
            spare.needsReauth = true
            try assertEqual(route(), busy.id)
            spare.needsReauth = false
            busy.usageSnapshot?.primary.resetAt = now.addingTimeInterval(3900)
            try assertEqual(route(), busy.id)
        }
        f += check("a quiet forecast cannot take the only spare before verified active work") {
            let quiet = widget([sample(-20,89,58),sample(-10,94,59),sample(0,99,60)])
            var busy = widget([sample(-20,85,58),sample(-10,90,59),sample(0,95,60)])
            busy.verifiedCallAt = now
            let spare = widget(base)
            let rows = [quiet, spare, busy]
            let book = DashboardBook.demo(StatusExport.make(widgets: rows, now: now))
            let backup = PlanningSignal.backups(rows, book: book, now: now)
            try assertEqual(backup[busy.id]?.id, spare.id)
            try assertTrue(backup[quiet.id] == nil)
        }
        f += check("Concurrent alerts share one plan and never double-book the only spare") {
            var first = widget([sample(-20,89,58),sample(-10,94,59),sample(0,99,60)])
            var later = widget([sample(-20,85,58),sample(-10,90,59),sample(0,95,60)])
            first.verifiedCallAt = now
            later.verifiedCallAt = now
            let spare = widget(base)
            let rows = [later,spare,first]
            let book = DashboardBook.demo(StatusExport.make(widgets: rows, now: now))
            let risks = ActiveQuotaRisk.resolve(rows, book:book, now:now)
            try assertEqual(risks.count, 2)
            try assertEqual(risks.first?.id, first.id)
            try assertEqual(risks.first?.backup?.id, spare.id)
            try assertTrue(risks.last?.backup == nil)
            let signals = PlanningSignal.evaluate(rows, book: book, now: now)
            try assertEqual(signals.filter { $0.kind == .switchSoon }.map { $0.source }, [first.id])
            try assertTrue(signals.contains { $0.kind == .interruption && $0.target == later.id })
        }
        f += check("Audit needs an explicitly observed scope with real activity and a covered deadline") {
            var weekly = sample(0,12,12)
            weekly.primary = weekly.secondary!
            weekly.secondary = nil
            try assertTrue(ForecastAudit.scope(weekly, vendor: "codex", unique: true).isEmpty)
            weekly.codexWeeklyOnly = true
            try assertTrue(ForecastAudit.scope(weekly, vendor: "codex", unique: false).isEmpty)
            try assertEqual(ForecastAudit.scope(weekly, vendor: "codex", unique: true)["wk"], ["wk"])
            let row = StatusExport.make(widgets: [widget([weekly])], now: now).accounts[0]
            func point(_ minute: Int, _ fraction: Double) -> QuotaHistory.Sample {
                .init(at: now.addingTimeInterval(Double(minute)*60), used: fraction, resetAt: week,
                      basis: .init(tier: "Pro", limit: nil), scope: ["wk"])
            }
            var log = QuotaHistory()
            let points = [point(-30,0.10),point(-15,0.11),point(0,0.12)]
            func evaluate(_ future: [QuotaHistory.Sample]) -> ForecastAudit.Outcome {
                log.samples["wk"] = points + future
                return ForecastAudit.outcome(log, row: row, label: "wk", start: now, minutes: 20)
            }
            try assertEqual(evaluate([point(15,0.13),point(30,0.14)]), .observed)
            try assertEqual(evaluate([point(15,0.12),point(30,0.12)]), .unknown)
            try assertEqual(evaluate([point(15,0.13),point(30,1)]), .unknown)
            var changed = point(20,1)
            changed.resetAt = week.addingTimeInterval(600)
            try assertEqual(evaluate([changed]), .unknown)
            try assertEqual(evaluate([point(15,1)]), .depleted)
            let result = ForecastAudit.evaluate(row: row, log: log, minutes: 20, now: now.addingTimeInterval(1200))
            var days = result
            days.record(.observed, at: now)
            days.record(.unknown, at: now.addingTimeInterval(86400))
            try assertEqual(days.weekdays.count + days.weekends.count, 1)
            try assertEqual(result.early, 1)
            try assertEqual(result.observed, 0)
            try assertEqual(result.replayVeto, 0)
        }
        f += check("short, medium and long tasks use the same evidence") {
            try assertEqual(decide(base, 20).code, "room")
            try assertEqual(decide(base), .risk("5h", now.addingTimeInterval(1800), short))
            try assertEqual(decide(base, 180).code, "risk")
        }
        f += check("long limit takes precedence and reset follows its own window") {
            let w = widget([sample(0,8,100)])
            try assertEqual(w.forecast(minutes: 90, now: now), .full("wk", week))
            try assertEqual(w.glanceAccount.resetAt, week)
            try assertEqual(decide([sample(0,100,100)]), .full("5h, wk", week))
            try assertEqual(widget([sample(0,100,100)]).glanceAccount.resetAt, week)
        }
        f += check("full without a reset never fabricates recovery") {
            var s = sample(0,8,100)
            s.secondary?.resetAt = nil
            try assertEqual(decide([s]), .full("wk", nil))
            s.primary.usedFraction = 1
            try assertEqual(decide([s]), .full("5h, wk", nil))
        }
        f += check("elapsed reset, absent week, duplicate and unsupported kinds hold") {
            var r = base
            r[2].secondary?.resetAt = now
            try assertEqual(decide(r,20).code,"stale")
            r[2].secondary = nil
            try assertEqual(decide(r,20).code,"missing")
            r[2].secondary = r[2].primary
            try assertEqual(decide(r,20).code,"missing")
            r[2].secondary?.kind = .unknown
            try assertEqual(decide(r,20).code,"missing")
        }
        f += check("a model only blocks the selected scope") {
            var s = base
            s[2].tertiary = .init(usedFraction: 1, resetAt: week, kind: .weekly, labelOverride: "model")
            let w = widget(s)
            try assertEqual(w.forecast(minutes: 20, now: now).code, "room")
            try assertEqual(w.forecast(minutes: 20, now: now, model: "model"), .full("model",week))
            try assertEqual(w.forecast(minutes: 20, now: now, model: "missing"), .hold(.missing))
            try assertEqual(w.glanceAccount.used, 0.85)
        }
        f += check("expired and failed readings never authorize work or exports") {
            var w = widget(base)
            try assertEqual(w.readingIssue(at: now.addingTimeInterval(300)), nil)
            try assertEqual(w.readingIssue(at: now.addingTimeInterval(301)), .stale)
            try assertEqual(w.readingIssue(at: now.addingTimeInterval(-1)), .stale)
            w.latestFailed = true
            try assertEqual(w.forecast(minutes: 20, now: now), .hold(.failure))
            try assertTrue(StatusExport.make(widgets:[w],now:now).accounts[0].stale)
            w.latestFailed = false
            w.restoredReading = true
            try assertTrue(StatusExport.make(widgets:[w],now:now).accounts[0].stale)
            w.identityMismatch = true
            try assertEqual(w.forecast(minutes: 20, now: now), .hold(.identity))
        }
        f += check("no rate from flat, decreasing, sparse, out-of-order or reset data") {
            for r in [[sample(-20,85,60),sample(-10,85,60),base[2]], [base[0],sample(-10,90,65),base[2]],
                      [base[1],base[2]], [base[1],base[0],base[2]], [sample(-40,70,50),base[1],base[2]]] {
                try assertEqual(decide(r,20).code,"samples")
            }
            var r = base
            r[1].primary.resetAt = now
            try assertEqual(decide(r,20).code,"samples")
        }
        f += check("dense readings still produce a ten-minute baseline") {
            let readings = (0...6).map { i in sample(-12+2*i, Double(79+i), Double(54+i)) }
            try assertEqual(decide(readings).code,"risk")
        }
        f += check("render latency does not turn a one hour gap into 61 minutes") {
            let end = now.addingTimeInterval(5400.9)
            try assertEqual(WorkForecast.gapMinutes(from: now.addingTimeInterval(1800), to: short, end: end), 60)
            try assertEqual(WorkForecast.gapMinutes(from: end, to: short, end: end), 0)
            try assertEqual(WorkForecast.gapMinutes(from: now, to: now.addingTimeInterval(1), end: end), 1)
        }
        f += check("exact task end is risky, exact reset is not") {
            try assertEqual(decide([sample(-20,78,58),sample(-10,80,59),sample(0,82,60)]).code,"risk")
            let r = [sample(-20,72,58),sample(-10,74,59),sample(0,76,60)]
            try assertEqual(decide(r,90).code,"room")
            try assertEqual(decide(r,180).code,"reset")
        }
        f += check("malformed sample combinations never yield room") {
            for duration in WorkForecast.durations {
                for index in 0...2 {
                    for invalid in [Double.nan, .infinity, -0.1, 1.1] {
                        var r = base
                        r[index].secondary?.usedFraction = invalid
                        try assertTrue(decide(r,duration).code != "room")
                    }
                }
            }
        }
        f += check("comparison excludes unapproved accounts and breaks ties by order") {
            let a = widget(base), b = widget(base)
            try assertEqual(WidgetViewModel.recommended([a,b],allowed:[b.id],minutes:20,now:now)?.id,b.id)
            try assertEqual(WidgetViewModel.recommended([a,b],allowed:[a.id,b.id],minutes:20,now:now)?.id,a.id)
            try assertEqual(WidgetViewModel.recommended([a,b],allowed:[b.id],minutes:90,now:now),nil)
        }

        f += check("a previous alert cannot contradict a new reading") {
            try assertTrue(!WorkWatch.Event.recovered.applies(to: .full("wk", week)))
            try assertTrue(!WorkWatch.Event.danger.applies(to: .room(short)))
            try assertTrue(!WorkWatch.Event.recovered.applies(to: .hold(.access)))
            try assertTrue(WorkWatch.Event.recovered.applies(to: .hold(.samples)))
            try assertTrue(WorkWatch.Event.danger.applies(to: .risk("5h",now,short)))
        }
        f += check("task alerts respect the original deadline and ignore stale recovery") {
            let current = widget(base)
            var watch = WorkWatch(id: current.id, end: now.addingTimeInterval(5400), minutes: 90,
                                  model: nil, waitingUntil: nil)
            try assertEqual(watch.update(current, now: now), .danger)
            try assertEqual(watch.update(current, now: now), nil)
            var spent = widget([sample(0,100,60)])
            spent.id = current.id
            try assertEqual(watch.update(spent, now: now), nil)
            var recovered = widget([sample(0,0,60)])
            recovered.id = current.id
            recovered.latestFailed = true
            try assertEqual(watch.update(recovered, now: now), nil)
            recovered.latestFailed = false
            try assertEqual(watch.update(recovered, now: now), nil)
            var resetWatch = WorkWatch(id: current.id, end: short.addingTimeInterval(3600), minutes: 90,
                                       model: nil, waitingUntil: short, resetOnly: true)
            try assertEqual(resetWatch.update(recovered, now: now), nil)
            recovered.usageSnapshot?.primary.resetAt = short.addingTimeInterval(18000)
            recovered.usageSnapshot?.fetchedAt = short
            recovered.lastSuccessAt = short
            recovered.latestFailed = true
            try assertEqual(resetWatch.update(recovered, now: short), nil)
            recovered.latestFailed = false
            try assertEqual(resetWatch.update(recovered, now: short), .recovered)
            try assertEqual(resetWatch.update(recovered, now: short), nil)
            let end = now.addingTimeInterval(1600)
            try assertEqual(current.forecast(minutes:90, now:now, deadline:end).code, "room")
            try assertEqual(watch.update(current, now:watch.end), nil)
        }
        f += check("selecting one model considers both of its windows") {
            var snapshot = base[2]
            var a = WindowUsage(usedFraction: 0.1, resetAt: short, kind: .fiveHour, labelOverride: "A short")
            var b = WindowUsage(usedFraction: 1, resetAt: week, kind: .weekly, labelOverride: "A long")
            a.modelScope = "A"
            b.modelScope = "A"
            snapshot.tertiary = a
            snapshot.extras = [b]
            try assertEqual(widget([snapshot]).forecast(minutes:20,now:now,model:"A"), .full("A long", week))
        }

        f += check("partial model data cannot clear a known weekly limit") {
            var series = base
            for i in series.indices {
                var a = series[i].primary
                a.labelOverride = "A short"
                a.modelScope = "A"
                var b = series[i].secondary!
                b.labelOverride = "A long"
                b.modelScope = "A"
                series[i].tertiary = a
                series[i].extras = [b]
            }
            try assertEqual(widget(series).forecast(minutes: 20, now: now, model: "A").code,"room")
            series[2].extras = []
            try assertEqual(widget(series).forecast(minutes: 20, now: now, model: "A"),.hold(.missing))
            try assertEqual(widget(series).forecast(minutes: 20, now: now).code,"room")
        }

        f += check("Grok weekly and monthly plans do not require 5h or reuse cached rates") {
            func grok(_ readings: [UsageSnapshot]) -> WorkForecast {
                var w = widget(readings)
                w.vendorID = "grok"
                return w.forecast(minutes: 20, now: now)
            }
            var weekly = base
            for i in weekly.indices {
                weekly[i].primary.kind = .weekly
                weekly[i].secondary = nil
            }
            try assertEqual(grok(weekly).code, "room")
            var monthly = weekly
            for i in monthly.indices { monthly[i].primary.kind = .monthly }
            try assertEqual(grok(monthly).code, "room")
            var both = weekly
            for i in both.indices { both[i].secondary = monthly[i].primary }
            both[2].secondary?.usedFraction = 1
            try assertEqual(grok(both), .full("mo", short))
            both[2].secondary?.usedFraction = 0.85
            both[2].secondary?.cached = true
            try assertEqual(grok(both), .hold(.samples))
            both[2].secondary = nil
            try assertEqual(grok(both), .hold(.missing))
        }
        f += check("Grok monthly failure blocks room while valid weekly-only plans still work") {
            var series = base
            for i in series.indices {
                series[i].primary.kind = .weekly
                series[i].secondary = nil
            }
            var w = widget(series)
            w.vendorID = "grok"
            try assertEqual(w.forecast(minutes: 20, now: now).code,"room")
            w.usageSnapshot?.monthlyLookupFailed = true
            try assertEqual(w.forecast(minutes: 20, now: now),.hold(.missing))
            try assertTrue(StatusExport.make(widgets: [w], now: now).accounts[0].stale)
            try assertTrue(w.glanceAccount.unavailable)
        }
        f += check("monthly readings tolerate scheduler jitter but do not learn from cache hits") {
            var history = WorkHistory()
            let last = 1803
            for (second,pct) in [(0,30), (450,30), (901,32), (1400,32), (last,34)] {
                var s = sample(0,Double(pct),0)
                s.fetchedAt = now.addingTimeInterval(Double(second - last))
                s.primary.kind = .monthly
                s.primary.cached = second == 450 || second == 1400
                s.secondary = nil
                history.record(s)
            }
            let latest = history.readings.last!.primary
            try assertTrue(history.exhaustion(for: latest, now: now) != nil)
            var cached = latest
            cached.cached = true
            try assertEqual(history.exhaustion(for: cached, now: now), nil)
        }
        f += check("rounding cannot turn usage below the cap into exhaustion") {
            try assertEqual(IslandGlance.percent(0.996), 99)
            try assertEqual(IslandGlance.percent(1), 100)
            try assertEqual(IslandGlance.percent(0.004), 1)
            try assertEqual(IslandGlance.percent(0), 0)
            let w = widget([sample(0,99.6,60)])
            try assertEqual(StatusExport.make(widgets: [w], now: now).accounts[0].windows.first?.usedPercent, 99)
        }
        f += check("Antigravity checks the selected model across reordered, unlabeled periods") {
            var readings = base
            for i in readings.indices {
                readings[i].primary.kind = .unknown
                readings[i].primary.labelOverride = "Flash"
                readings[i].secondary = .init(usedFraction: 1, resetAt: week, kind: .unknown, labelOverride: "Pro")
            }
            let flash = readings[1].primary
            readings[1].primary = readings[1].secondary!
            readings[1].secondary = flash
            var w = widget(readings)
            w.vendorID = "agy"
            try assertEqual(w.forecast(minutes: 20, now: now), .hold(.chooseModel))
            try assertEqual(w.forecast(minutes: 20, now: now, model: "Flash").code, "room")
            try assertEqual(w.forecast(minutes: 20, now: now, model: "Pro"), .full("Pro", week))
            try assertEqual(w.forecast(minutes: 20, now: now, model: "Missing"), .hold(.missing))
            w.usageSnapshot?.primary.resetAt = nil
            try assertEqual(w.forecast(minutes: 20, now: now, model: "Flash"), .hold(.missing))
        }
        f += check("Claude weekly quota and a separate model limit are both respected") {
            var s = base
            s[2].tertiary = .init(usedFraction: 1, resetAt: week, kind: .weekly, labelOverride: "Fable")
            var w = widget(s)
            w.vendorID = "claude"
            try assertEqual(w.forecast(minutes: 20, now: now).code, "room")
            try assertEqual(w.forecast(minutes: 20, now: now, model: "Fable"), .full("Fable", week))
        }

        f += check("overview reads the four service types and rejects duplicate identities or bad percentages") {
            var rows = UsageOverview.examples(at: now)
            let data = try StatusExport.encode(rows)
            try assertEqual(try UsageOverview.read(data), rows)
            rows.accounts.append(rows.accounts[0])
            try assertTrue((try? UsageOverview.read(StatusExport.encode(rows))) == nil)
            rows.accounts.removeLast()
            rows.accounts[0].windows[0].usedPercent = 101
            try assertTrue((try? UsageOverview.read(StatusExport.encode(rows))) == nil)
            try assertEqual(try UsageOverview.read(StatusExport.encode(.init(generatedAt: now, accounts: []))).accounts.count, 0)
        }
        f += check("legacy status must be fresh and healthy even when stale flag is false") {
            var row = UsageOverview.examples(at: now).accounts[0]
            try assertTrue(row.current(at: now, generated: now))
            try assertTrue(!row.current(at: now.addingTimeInterval(301), generated: now))
            row.health = "error"
            try assertTrue(!row.current(at: now, generated: now))
        }
        f += check("scenario stops at the first reset and never projects across a boundary") {
            func scenario(_ used: Int, reset: Int?, rate: Int = 30) -> QuotaScenario {
                QuotaScenario(window: .init(label: "wk", usedPercent: used, resetAt: reset.map { now.addingTimeInterval(Double($0 * 60)) }),
                              now: now, minutes: 90, rate: Double(rate))
            }
            try assertEqual(scenario(85, reset: 120).gap, 60)
            try assertEqual(scenario(85, reset: 40).gap, 10)
            try assertTrue(!scenario(85, reset: 30).reachesLimit)
            try assertEqual(scenario(0, reset: 20).endPercent, 10)
            try assertEqual(scenario(100, reset: 0).gap, 0)
            try assertEqual(scenario(100, reset: 100, rate: 0).gap, 90)
            try assertEqual(scenario(80, reset: nil).gap, 0)
            try assertTrue(!scenario(85, reset: 120, rate: 0).reachesLimit)
        }

        let id = AccountUsageReader.identity(provider: "codex",account: "fixture-a")!
        let json = #"{"accountId":"fixture-a","ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1900000000},"secondary":{"usedPercent":96,"windowDurationMins":10080,"resetsAt":1900100000}}}"#
        f += check("App Server requires an exact bound account and finite quota") {
            let result = try CodexAppServer.parse(Data(json.utf8),expected:id)
            try assertEqual(result.primary.kind,.fiveHour)
            try assertEqual(result.secondary?.usedFraction,0.96)
            for bad in [json.replacingOccurrences(of:"fixture-a",with:"fixture-b"),
                        json.replacingOccurrences(of:"fixture-a",with:""),
                        json.replacingOccurrences(of:":12,",with:":101,"),
                        json.replacingOccurrences(of:":12,",with:":true,")] {
                try assertTrue((try? CodexAppServer.parse(Data(bad.utf8),expected:id)) == nil)
            }
        }
        f += check("blocked model, wrong bucket id and blocked wallet never authorize usage") {
            var payload = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String:Any]
            var bucket = payload["rateLimits"] as! [String:Any]
            bucket["limitId"] = "spark"
            bucket["spendControlReached"] = true
            payload["rateLimitsByLimitId"] = ["spark":bucket]
            let blocked = try CodexAppServer.parse(JSONSerialization.data(withJSONObject: payload),expected:id)
            try assertEqual(blocked.tertiary?.accessBlocked, true)
            try assertEqual(blocked.ordinaryUsageAllowed,true)
            payload["rateLimitsByLimitId"] = ["different":bucket]
            try assertTrue((try? CodexAppServer.parse(JSONSerialization.data(withJSONObject:payload),expected:id)) == nil)
            payload["rateLimitsByLimitId"] = nil
            bucket["limitId"] = "codex"
            bucket["spendControlReached"] = false
            bucket["rateLimitReachedType"] = "workspace_member_credits_depleted"
            payload["rateLimits"] = bucket
            let denied = try CodexAppServer.parse(JSONSerialization.data(withJSONObject:payload),expected:id)
            try assertEqual(denied.ordinaryUsageAllowed,false)
        }
        f += check("a crash during login restores the pinned account") {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:home) }
            try Data(id.utf8).write(to:CodexAppServer.binding(home))
            func login(_ account: String) throws {
                try Data(#"{"tokens":{"access_token":"test","account_id":"\#(account)"}}"#.utf8)
                    .write(to:home.appendingPathComponent("auth.json"))
            }
            try login("fixture-a")
            _ = CredentialStore.PriorFiles.stash(CodexAdapter.authFiles(codexHome: home))
            try login("fixture-b")
            CodexAppServer.recoverLogin(in:home)
            try assertEqual(CodexAppServer.localID(home),id)
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:home) }
            let child = home.appendingPathComponent("server")
            let script = """
            #!/bin/sh
            test "$CODEX_HOME" = "$HOME" && test -z "$OPENAI_API_KEY" || exit 10
            read -r init
            echo '{"id":1,"result":{}}'
            read -r initialized
            read -r account
            echo '{"id":2,"result":{"account":{"type":"chatgpt"}}}'
            read -r usage
            echo '{"method":"account/updated"}'
            echo '{"id":3,"result":\(json)}'
            """
            try Data(script.utf8).write(to: child)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:child.path)
            let data = try await CodexAppServer.read(binary:child.path,home:home)
            try assertEqual(try CodexAppServer.parse(data,expected:id).ordinaryUsageAllowed,true)
            print("  ✓ isolated stdio handshake accepts only matched account responses")
            try Data("#!/bin/sh\nread -r init\nexec /bin/sleep 3\n".utf8).write(to: child)
            let start = Date()
            do {
                _ = try await CodexAppServer.read(binary:child.path,home:home,timeout:.milliseconds(100))
                f += 1
            } catch CodexAppServer.Failure.unavailable {
                try assertTrue(Date().timeIntervalSince(start) < 2)
                print("  ✓ unresponsive server times out before the next poll")
            }
        } catch {
            f += 1
            print("  ✗ stdio handshake failed: \(error)")
        }
        return f
    }
}
