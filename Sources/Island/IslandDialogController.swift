import AppKit
import SwiftUI

/// Dark modal panel for rename / confirm / alerts.
/// Same level strategy as prefs — sits above the island, never a sheet on it.
@MainActor
final class IslandDialogController: NSWindowController, NSWindowDelegate {
    static let shared = IslandDialogController()
    static let width: CGFloat = 320

    /// Open modal dialogs. A dialog can open while another is up (a login
    /// finishing under a reset confirm); each gets its own panel.
    private var depth = 0
    var isOpen: Bool { depth > 0 }
    /// Non-modal login wait (does not use runModal).
    private(set) var isProgressOpen = false

    private enum Outcome {
        case cancelled
        case confirmed
        case text(String)
    }

    private var outcome: Outcome = .cancelled
    private var progressCancel: (() -> Void)?
    private var progressPanel: NSPanel?
    /// Made room for the browser. From then on the window stays where the user drags it.
    private var progressAside = false

    private init() {
        let panel = Self.makePanel()
        super.init(window: panel)
        adopt(panel)
        // Modal dialogs hide while the app is inactive and come back on activation.
        // The sign-in window stays, but out of the browser's way. Release the island
        // for both; nothing may hold it expanded over the other app.
        let center = NotificationCenter.default
        for (name, visible) in [
            (NSApplication.didResignActiveNotification, false),
            (NSApplication.didBecomeActiveNotification, true)
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    let dialogs = IslandDialogController.shared
                    guard dialogs.isOpen || dialogs.isProgressOpen else { return }
                    if !visible { dialogs.moveProgressAside() }
                    center.post(.dashIslandDialogOpenChanged, visible)
                }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func makePanel() -> DialogPanel {
        let panel = DialogPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 180),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Dash Island"
        applyChrome(to: panel)
        return panel
    }

    /// Black, movable and above the island, with no title bar controls.
    private static func applyChrome(to panel: NSPanel) {
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .black
        panel.isFloatingPanel = true
        panel.level = .islandDialog
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton, .closeButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
    }

    /// Center on the island's screen, raised a little above the middle.
    private static func place(_ panel: NSPanel, raisedBy lift: CGFloat) {
        guard let screen = NotchInfo.preferredScreen() else {
            panel.center()
            return
        }
        let area = screen.visibleFrame
        let size = panel.frame.size
        let origin = NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2 + lift)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private static func host<V: View>(_ view: V) -> NSHostingController<V> {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        return host
    }

    private func adopt(_ panel: DialogPanel) {
        panel.delegate = self
        panel.onCancel = { [weak self] in
            if self?.isOpen == true { self?.finish(.cancelled) }
        }
    }

    // MARK: - Public API

    /// Blocking text prompt. Returns `nil` if cancelled.
    @discardableResult
    func runTextPrompt(
        title: String,
        message: String,
        defaultValue: String,
        confirmTitle: String,
        vendorID: VendorID? = nil
    ) -> String? {
        let view = IslandTextPromptView(
            title: title,
            message: message,
            defaultValue: defaultValue,
            confirmTitle: confirmTitle,
            vendorID: vendorID,
            onConfirm: { [weak self] text in
                self?.finish(.text(text))
            },
            onCancel: { [weak self] in
                self?.finish(.cancelled)
            }
        )
        switch present(view, height: vendorID == nil ? 210 : 236) {
        case .text(let s): return s
        default: return nil
        }
    }

    /// Blocking confirm. Returns whether the user confirmed.
    @discardableResult
    func runConfirm(
        title: String,
        message: String,
        confirmTitle: String,
        isDestructive: Bool = false,
        showCancel: Bool = true
    ) -> Bool {
        let view = IslandConfirmView(
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            isDestructive: isDestructive,
            showCancel: showCancel,
            onConfirm: { [weak self] in self?.finish(.confirmed) },
            onCancel: { [weak self] in self?.finish(.cancelled) }
        )
        if case .confirmed = present(view, height: 168) { return true }
        return false
    }

    /// Non-modal progress while CLI login runs. Cancel invokes `onCancel` once.
    /// The login happens in a browser or Terminal, maybe on another Space, so the
    /// window stays up there too.
    func showProgress(
        title: String,
        message: String,
        vendorID: VendorID? = nil,
        onCancel: @escaping () -> Void
    ) {
        hideProgress()
        progressCancel = onCancel

        let view = IslandProgressView(
            title: title,
            message: message,
            vendorID: vendorID,
            onCancel: { [weak self] in
                let cb = self?.progressCancel
                self?.progressCancel = nil
                self?.hideProgress()
                cb?()
            }
        )
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        Self.applyChrome(to: panel)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentViewController = Self.host(view)
        panel.setContentSize(NSSize(width: Self.width, height: vendorID == nil ? 180 : 200))
        Self.place(panel, raisedBy: 40)

        progressPanel = panel
        progressAside = false
        isProgressOpen = true
        NotificationCenter.default.post(.dashIslandDialogOpenChanged, true)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    /// Bottom right, once per login. The page has its form in the middle, and
    /// password managers open from the browser's toolbar at the top right.
    private func moveProgressAside() {
        guard let panel = progressPanel, !progressAside,
              let area = NotchInfo.preferredScreen()?.visibleFrame else { return }
        progressAside = true
        panel.setFrameOrigin(NSPoint(x: area.maxX - panel.frame.width - 16, y: area.minY + 16))
    }

    func hideProgress() {
        progressPanel?.orderOut(nil)
        progressPanel?.contentViewController = nil
        progressPanel = nil
        progressCancel = nil
        if isProgressOpen {
            isProgressOpen = false
            if !isOpen {
                NotificationCenter.default.post(.dashIslandDialogOpenChanged, false)
            }
        }
    }

    // MARK: - Presentation

    /// Runs one modal dialog and returns how it ended. A dialog opened while
    /// another is up gets a fresh panel: sharing the panel swapped the outer
    /// content, then hid it while the outer modal session kept running, so the
    /// app ignored clicks with no visible dialog.
    private func present<V: View>(_ view: V, height: CGFloat) -> Outcome {
        hideProgress()
        guard let base = window as? DialogPanel else { return .cancelled }
        let panel: DialogPanel
        if isOpen {
            panel = Self.makePanel()
            adopt(panel)
        } else {
            panel = base
        }
        // The outer dialog has not ended yet; keep its slot for when it does.
        let outer = outcome
        outcome = .cancelled

        let host = Self.host(view)
        panel.contentViewController = host

        // The given height is a floor: long messages (alerts, reset notes) grow
        // the panel instead of clipping the buttons.
        let fit = host.sizeThatFits(in: CGSize(width: Self.width, height: 2_000))
        let screenMax = (NotchInfo.preferredScreen()?.visibleFrame.height ?? 800) - 80
        panel.setContentSize(NSSize(width: Self.width, height: min(screenMax, max(height, ceil(fit.height)))))

        NSApp.activate(ignoringOtherApps: true)
        Self.place(panel, raisedBy: 20)

        depth += 1
        if depth == 1 {
            NotificationCenter.default.post(.dashIslandDialogOpenChanged, true)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()

        // Modal session — returns when finish() calls stopModal.
        NSApp.runModal(for: panel)

        panel.orderOut(nil)
        panel.contentViewController = nil
        depth -= 1
        if depth == 0 {
            NotificationCenter.default.post(.dashIslandDialogOpenChanged, false)
        } else {
            // Return / Escape go to the key window; hand them back to the outer dialog.
            NSApp.modalWindow?.makeKeyAndOrderFront(nil)
        }
        let result = outcome
        outcome = outer
        return result
    }

    private func finish(_ outcome: Outcome) {
        self.outcome = outcome
        NSApp.stopModal()
    }

    func windowWillClose(_ notification: Notification) {
        if isOpen {
            finish(.cancelled)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isOpen {
            finish(.cancelled)
            return false
        }
        return true
    }
}

/// Escape always cancels — also when Return is bound to Cancel (destructive confirm).
private final class DialogPanel: NSPanel {
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

extension Notification.Name {
    static let dashIslandDialogOpenChanged = Notification.Name("dashIslandDialogOpenChanged")
}
