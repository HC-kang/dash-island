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

/// The two visible hints and the scroll handler share the same destinations.
struct IslandGroupNeighbors: Equatable {
    var above: DashboardBook.Folder?
    var below: DashboardBook.Folder?

    var isEmpty: Bool { above == nil && below == nil }
    subscript(_ direction: IslandGroupScroll.Direction) -> DashboardBook.Folder? {
        direction == .up ? above : below
    }
}

extension DashboardBook {
    func folderID(for widget: WidgetViewModel) -> UUID? {
        profiles[widget.dashboardID]?.folder
    }

    /// Accounts of one group, or all of them without a group.
    func widgets(_ all: [WidgetViewModel], in group: UUID?) -> [WidgetViewModel] {
        guard let group else { return all }
        return all.filter { folderID(for: $0) == group }
    }

    fileprivate func occupiedGroups(_ widgets: [WidgetViewModel]) -> [Folder] {
        let occupied = Set(widgets.compactMap { folderID(for: $0) })
        return folders.filter { occupied.contains($0.id) }
    }

    /// Follow the saved order, including renamed groups. "All groups" remains
    /// an explicit menu choice so scrolling cannot reveal unrelated accounts.
    func islandGroup(from focus: UUID?, direction: IslandGroupScroll.Direction,
                     widgets: [WidgetViewModel]) -> UUID? {
        islandNeighbors(from: focus, widgets: widgets)[direction]?.id
    }

    func islandNeighbors(from focus: UUID?, widgets: [WidgetViewModel]) -> IslandGroupNeighbors {
        let groups = occupiedGroups(widgets)
        guard groups.count >= 2 else { return .init() }
        guard let index = groups.firstIndex(where: { $0.id == focus }) else {
            return .init(above: groups[0], below: groups[1])
        }
        return .init(above: index > 0 ? groups[index - 1] : nil,
                     below: index + 1 < groups.count ? groups[index + 1] : nil)
    }
}

/// Nil identifies the unfiltered row. It can enter and leave like a folder.
struct IslandGroupSlide: Equatable {
    static let duration: TimeInterval = 0.30
    let from: UUID?
    let to: UUID?
    let direction: IslandGroupScroll.Direction

    init?(from: UUID?, to: UUID?, book: DashboardBook, widgets: [WidgetViewModel],
          motion: MotionPolicy.Conditions) {
        guard from != to, motion.allowsMotion else { return nil }
        self.from = from
        self.to = to
        let order = book.occupiedGroups(widgets).map(\.id)
        if let from, let to, let old = order.firstIndex(of: from), let new = order.firstIndex(of: to) {
            direction = new < old ? .up : .down
        } else {
            // All and an empty selection both navigate from the first occupied group.
            direction = to == nil || to == order.first ? .up : .down
        }
    }

    func entryOffset(height: CGFloat) -> CGFloat {
        direction == .up ? -height : height
    }
}
