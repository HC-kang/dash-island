import AppKit

/// Recognize one group change per gesture. Leave horizontal scrolling to AppKit.
struct IslandGroupScroll {
    enum Direction { case up, down }
    enum Result: Equatable { case forward, consume, move(Direction) }

    private enum State { case deciding, forwarding, switched }
    private var state: State = .deciding
    private var phased = false
    private var lastWheel: (time: TimeInterval, precise: Bool)?
    private var horizontal: CGFloat = 0
    private var vertical: CGFloat = 0

    mutating func handle(x: CGFloat, y: CGFloat, precise: Bool, phase: NSEvent.Phase,
                         momentum: NSEvent.Phase, time: TimeInterval, enabled: Bool) -> Result {
        if !momentum.isEmpty || !phase.intersection([.mayBegin, .ended, .cancelled]).isEmpty {
            phased = false
            lastWheel = nil
            return !momentum.isEmpty && state == .switched ? .consume : .forward
        }

        // Wheels without gesture phases start a new burst only after a pause.
        if phase.isEmpty {
            let continuing = lastWheel.map {
                $0.precise == precise && (0..<0.32).contains(time - $0.time)
            } ?? false
            if !continuing { self = Self() }
            lastWheel = (time, precise)
            phased = false
        } else if phase.contains(.began) {
            self = Self()
            phased = true
        } else if !phased || !phase.contains(.changed) {
            return .forward
        }

        guard enabled else {
            state = .forwarding
            return .forward
        }
        switch state {
        case .forwarding: return .forward
        case .switched: return .consume
        case .deciding: break
        }

        // Count lateral travel even if the user doubles back. Once an account
        // scroll starts, a vertical tail cannot switch groups until fingers lift.
        if precise {
            horizontal += abs(x)
            vertical += y
            if horizontal >= 8 && abs(vertical) < 3 * horizontal {
                state = .forwarding
                return .forward
            }
            guard abs(vertical) >= 64, abs(vertical) >= 3 * horizontal else { return .forward }
        } else {
            // A single accelerated wheel tick may report several lines.
            guard x == 0 else { state = .forwarding; return .forward }
            guard y != 0 else { return .forward }
            if y * vertical < 0 { vertical = 0 }
            vertical += y > 0 ? 1 : -1
            guard abs(vertical) >= 3 else { return .consume }
        }

        state = .switched
        return .move(vertical > 0 ? .up : .down)
    }
}

extension DashboardBook {
    func folderID(for widget: WidgetViewModel) -> UUID? {
        profiles[widget.vendorID + "/" + widget.id.short]?.folder
    }

    /// Follow the saved order, including renamed groups. "All groups" remains
    /// an explicit menu choice so scrolling cannot reveal unrelated accounts.
    func islandGroup(from focus: UUID?, direction: IslandGroupScroll.Direction,
                     widgets: [WidgetViewModel]) -> UUID? {
        let occupied = Set(widgets.compactMap { folderID(for: $0) })
        let ids = folders.map(\.id).filter(occupied.contains)
        guard ids.count >= 2 else { return nil }
        guard let focus, let index = ids.firstIndex(of: focus) else {
            return direction == .up ? ids[0] : ids[1]
        }
        let target = index + (direction == .up ? -1 : 1)
        return ids.indices.contains(target) ? ids[target] : nil
    }
}
