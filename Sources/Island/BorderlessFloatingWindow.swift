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

extension NSWindow {
    /// Show one SwiftUI host over the whole window. Its shadows and tips may
    /// draw past the layer.
    func mount(_ host: NSView) {
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        contentView = host
        host.layer?.masksToBounds = false
    }
}

extension NSWindow.Level {
    /// Details open over the island, which sits at `popUpMenu`.
    static let islandDetails = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    /// Dialogs open over the details that raised them.
    static let islandDialog = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
}
