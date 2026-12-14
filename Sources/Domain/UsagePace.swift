import Foundation

/// "When do I run out?" from the burn ratio. With cruise = (1 − u) / timeToReset
/// and ratio = v / cruise, the time to exhaustion is timeToReset / ratio, so a
/// ratio at or below 1 lasts until the reset. Rounded to 10 minutes: the API
/// reports integer percents, so finer times would be false precision.
enum UsagePace {
    static func exhaustion(used: Double, resetAt: Date?, ratio: Double, now: Date) -> Date? {
        guard let resetAt, ratio > 1, used < 1 else { return nil }
        let toReset = resetAt.timeIntervalSince(now)
        guard toReset > 0 else { return nil }
        let seconds = (toReset / ratio / 600).rounded(.down) * 600
        return now.addingTimeInterval(seconds)
    }

    /// "out at 14:00, before the 16:00 reset" or "lasts until the 16:00 reset".
    static func line(used: Double, resetAt: Date?, ratio: Double, now: Date,
                     calendar: Calendar = .current) -> String? {
        guard let resetAt, ratio > 0, used < 1, resetAt > now else { return nil }
        let reset = clock(resetAt, now: now, calendar: calendar)
        if let eta = exhaustion(used: used, resetAt: resetAt, ratio: ratio, now: now) {
            let out = clock(eta, now: now, calendar: calendar)
            return String(localized: "out at \(out), before the \(reset) reset")
        }
        return String(localized: "lasts until the \(reset) reset")
    }

    /// "14:00" today, "Thu 14:00" on another day; the weekday follows the UI language.
    static func clock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute, .weekday], from: date)
        let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        guard !calendar.isDate(date, inSameDayAs: now), let wd = c.weekday else { return hm }
        var names = calendar
        names.locale = .ui
        return names.shortWeekdaySymbols[wd - 1] + " " + hm
    }
}

extension WidgetViewModel {
    /// The animated needle is not evidence of remaining work time.
    func paceLine(now: Date) -> String? {
        if let issue = readingIssue(at: now) { return issue.label }
        if case .full(let name, let reset) = forecast(minutes: 90, now: now) {
            let label = String(localized: "\(WorkForecast.windowName(name)) limit reached")
            guard let reset else { return label }
            return label + " / " + UsagePace.clock(reset, now: now)
        }
        return nil
    }
}
