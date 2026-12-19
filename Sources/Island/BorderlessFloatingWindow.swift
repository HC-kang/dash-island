import AppKit

final class BorderlessFloatingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // Inspect the gesture before the horizontal account scroll view handles it.
    var onScrollWheel: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, onScrollWheel?(event) == true { return }
        super.sendEvent(event)
    }
}
