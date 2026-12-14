import Foundation

/// Restarts the app when the main thread stops answering.
///
/// A Combine lock deadlock (2026-11-23) froze the island for 13 hours while the
/// process stayed alive, so nothing restarted it. A background timer pings the
/// main run loop; an unanswered ping older than `limit` logs, relaunches the
/// bundle and aborts (the abort leaves a crash report with the stuck stacks).
///
/// Uptime clock: it stops during system sleep, so a long sleep is not a stall.
/// The pong is a run-loop block in common modes, not `DispatchQueue.main`:
/// a modal opened inside a main-queue block or a MainActor Task does not
/// drain the main queue again, but it does run common-mode blocks (tested).
final class MainThreadWatchdog: @unchecked Sendable {
    static let shared = MainThreadWatchdog()

    private let queue = DispatchQueue(label: "dev.dashisland.watchdog", qos: .utility)
    private let lock = NSLock()
    private var pingSentAt: UInt64?
    private var timer: DispatchSourceTimer?

    static let limitNanos: UInt64 = 60 * 1_000_000_000

    /// Whether an unanswered ping sent at `sentAt` counts as a stall at `now`.
    static func isStalled(sentAt: UInt64?, now: UInt64, limit: UInt64 = limitNanos) -> Bool {
        guard let sentAt, now > sentAt else { return false }
        return now - sentAt >= limit
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 10, repeating: 10)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        let sent = pingSentAt
        if sent == nil { pingSentAt = now }
        lock.unlock()

        if sent == nil {
            let main = CFRunLoopGetMain()
            CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                self?.lock.lock()
                self?.pingSentAt = nil
                self?.lock.unlock()
            }
            CFRunLoopWakeUp(main)
            return
        }
        guard Self.isStalled(sentAt: sent, now: now) else { return }
        let seconds = (now - sent!) / 1_000_000_000
        Log.app.error("main thread stalled \(seconds)s; relaunching")
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", Bundle.main.bundlePath]
        try? open.run()
        open.waitUntilExit()
        abort()
    }
}
