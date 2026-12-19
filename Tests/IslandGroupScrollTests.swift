import AppKit

enum IslandGroupScrollSuite {
    static func run() -> Int {
        print("IslandGroupScroll")
        var failures = 0
        var scroll = IslandGroupScroll()
        func send(_ x: CGFloat, _ y: CGFloat, _ phase: NSEvent.Phase = .changed,
                  momentum: NSEvent.Phase = [], enabled: Bool = true) -> IslandGroupScroll.Result {
            scroll.handle(x: x, y: y, precise: true, phase: phase, momentum: momentum,
                          time: 0, enabled: enabled)
        }
        func wheel(_ time: TimeInterval, _ y: CGFloat, x: CGFloat = 0,
                   precise: Bool = false) -> IslandGroupScroll.Result {
            scroll.handle(x: x, y: y, precise: precise, phase: [], momentum: [],
                          time: time, enabled: true)
        }

        failures += check("vertical travel accumulates to 64 points once per gesture") {
            try assertEqual(send(0, 30, .began), .forward)
            try assertEqual(send(0, 33), .forward)
            try assertEqual(send(0, 1), .move(.up))
            try assertEqual(send(0, -180), .consume)
            try assertEqual(send(0, 0, .ended), .forward)
            try assertEqual(send(0, -64, .began), .move(.down))
        }
        failures += check("a horizontal start locks both ways even on reversal and a long vertical tail") {
            for x: CGFloat in [-8, 8] {
                try assertEqual(send(x, 1, .began), .forward)
                try assertEqual(send(-x, 90), .forward)
                try assertEqual(send(0, 180), .forward)
                try assertEqual(send(0, 0, .ended), .forward)
                try assertEqual(send(1, -100, [], momentum: .changed), .forward)
            }
        }
        failures += check("diagonals need three times the total lateral travel, including backtracking") {
            try assertEqual(send(22, 65, .began), .forward)
            try assertEqual(send(0, 90), .forward)
            try assertEqual(send(-22, -66, .began), .move(.down))
            try assertEqual(send(7, 20, .began), .forward)
            try assertEqual(send(-7, 4), .forward)
            try assertEqual(send(0, 90), .forward)
        }
        failures += check("short, cancelled, orphaned and inertial gestures cannot combine") {
            scroll = IslandGroupScroll()
            try assertEqual(send(0, 80, .changed), .forward)
            try assertEqual(send(0, 80, .mayBegin), .forward)
            try assertEqual(send(0, 50, .began), .forward)
            try assertEqual(send(0, 90, .stationary), .forward)
            try assertEqual(send(0, -40), .forward)
            try assertEqual(send(0, 50), .forward)
            try assertEqual(send(0, 120, .cancelled), .forward)
            try assertEqual(send(0, 120, .changed), .forward)
            try assertEqual(send(0, -120, [], momentum: .began), .forward)
            try assertEqual(send(0, -30, .began), .forward)
            try assertEqual(send(0, -200, [], momentum: .changed), .forward)
            try assertEqual(send(0, -100), .forward)
        }
        failures += check("a blocked gesture stays blocked after the pointer or modifiers change") {
            try assertEqual(send(0, 48, .began), .forward)
            try assertEqual(send(0, 10, enabled: false), .forward)
            try assertEqual(send(0, 80), .forward)
            try assertEqual(send(0, 120, .began, enabled: false), .forward)
            try assertEqual(send(0, 70), .forward)
            try assertEqual(send(0, 64, .began), .move(.up))
        }
        failures += check("wheel requires three like ticks and ignores acceleration and repeats") {
            try assertEqual(wheel(1, 20), .consume)
            try assertEqual(wheel(1.1, -2), .consume)
            try assertEqual(wheel(1.2, -2), .consume)
            try assertEqual(wheel(1.3, -2), .move(.down))
            try assertEqual(wheel(1.4, 5), .consume)
            try assertEqual(wheel(2, 1), .consume)
            try assertEqual(wheel(2.1, 1), .consume)
            try assertEqual(wheel(2.5, 1), .consume)
            try assertEqual(wheel(2.6, 1), .consume)
            try assertEqual(wheel(2.7, 1), .move(.up))
        }
        failures += check("horizontal wheels and phase-less precise scrolling use separate bursts") {
            try assertEqual(wheel(3.5, 5, x: 1), .forward)
            for t in [3.6, 3.7, 3.8] { try assertEqual(wheel(t, 2), .forward) }
            try assertEqual(wheel(4.5, -40, precise: true), .forward)
            try assertEqual(wheel(4.6, -24, precise: true), .move(.down))
            try assertEqual(wheel(4.7, -125, precise: true), .consume)
            try assertEqual(wheel(5.1, 50, precise: true), .forward)
            try assertEqual(wheel(5.2, 1), .consume)
            try assertEqual(wheel(5.3, 1), .consume)
            try assertEqual(wheel(5.4, 1), .move(.up))
        }

        failures += check("group scrolling uses current widgets, saved order and IDs, never a hidden account") {
            func widget() -> WidgetViewModel {
                WidgetViewModel(id: UUID(), title: "Same", vendorID: "codex", tint: .codex,
                    primaryFraction: 0, secondaryFraction: nil, usedPrimaryFraction: 0, centerPercent: 0,
                    burnRatio: 0, hoverWindows: [], errorCaption: nil, isAwaitingFirstSample: false)
            }
            var book = DashboardBook()
            book.folders[0].name = "Renamed"
            let first = book.folders[0].id, second = book.folders[1].id
            let a = widget(), b = widget(), c = widget()
            let widgets = [b, a, c]
            let all = { (direction: IslandGroupScroll.Direction) in
                book.islandGroup(from: nil, direction: direction, widgets: widgets)
            }
            try assertEqual(all(.up), nil)
            book.profiles["codex/" + a.id.short] = .init(folder: first)
            book.profiles["claude/" + b.id.short] = .init(folder: second)
            try assertEqual(all(.down), nil)
            book.profiles["codex/" + b.id.short] = .init(folder: second)
            try assertEqual(all(.up), first)
            try assertEqual(all(.down), second)
            try assertEqual(book.islandGroup(from: first, direction: .down, widgets: widgets), second)
            try assertEqual(book.islandGroup(from: second, direction: .up, widgets: widgets), first)
            try assertEqual(book.islandGroup(from: first, direction: .up, widgets: widgets), nil)
            try assertEqual(book.islandGroup(from: second, direction: .down, widgets: widgets), nil)
            let third = DashboardBook.Folder(name: "Lab")
            book.folders += [.init(name: "Empty"), third]
            book.profiles["codex/" + c.id.short] = .init(folder: third.id)
            try assertEqual(book.islandGroup(from: second, direction: .down, widgets: widgets), third.id)
            try assertEqual(book.islandGroup(from: third.id, direction: .up, widgets: widgets), second)
        }
        return failures
    }
}
