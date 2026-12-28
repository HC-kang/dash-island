import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
final class IslandWindowController {
    let window: BorderlessFloatingWindow
    let model: IslandModel
    #if ISLAND_COMPACT
    private let compactHost: CompactIslandHost
    #endif
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var sizeCancellable: AnyCancellable?
    private var groupCancellable: AnyCancellable?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var spaceRevealTask: Task<Void, Never>?
    private var screensAsleep = false
    /// Last other app that was frontmost, and the app to hand focus back to
    /// when the island collapses after a click activated us.
    private var lastOtherApp: NSRunningApplication?
    private var focusReturnApp: NSRunningApplication?
    /// While true, the full window receives mouse events so drags aren't killed.
    private var dragActive = false
    private var groupScroll = IslandGroupScroll()
    private var pointerInside = false
    /// Follow-cursor hysteresis: candidate screen + pending switch task.
    private var followCandidateStableID: String?
    private var followCandidateTask: Task<Void, Never>?
    /// Follow-cursor fast path: frame of the display the pointer was last resolved on.
    private var lastPointerScreenFrame: NSRect?
    /// True while exit-up / enter-down hop is running.
    private var isFollowTransitioning = false
    /// Brief dwell so a bezel graze doesn't hop — keep short; hop animation covers the rest.
    private static let followHysteresisNs: UInt64 = 120_000_000
    private static let followExitDuration: TimeInterval = 0.14
    private static let followEnterDuration: TimeInterval = 0.18

    init() {
        let notch = NotchInfo.detect(from: DisplayInfo.currentScreen())
        model = IslandModel(notch: notch)
        Log.window.info(
            "notch width=\(notch.width) height=\(notch.height) hasNotch=\(notch.hasNotch) minX=\(notch.screenMinX.map { String(format: "%.1f", $0) } ?? "nil")"
        )

        window = BorderlessFloatingWindow(
            contentRect: NSRect(origin: .zero, size: model.canvasSize),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .popUpMenu
        // Not `canJoinAllSpaces` — that glues the island across Mission Control
        // swipes. Follow the active desktop; it slides away with the old space.
        // `.transient`, not `.stationary`: Mission Control hides the island.
        // Stationary kept it on top there, and hovering the Spaces bar expanded
        // it over the desktop thumbnails.
        window.collectionBehavior = [
            .moveToActiveSpace,
            .transient,
            .fullScreenAuxiliary,
            .ignoresCycle
        ]
        window.isMovable = false
        window.acceptsMouseMovedEvents = true
        window.ignoresMouseEvents = true
        window.alphaValue = 1

        #if ISLAND_COMPACT
        let host = CompactIslandHost(model: model)
        compactHost = host
        #else
        let host = IslandHostingView(rootView: IslandRootView(model: model))
        #endif
        window.mount(host)
        window.onScrollWheel = { [weak self] event in self?.handleScrollWheel(event) ?? false }

        // @Published sends before assignment. Menu choices and scroll gestures
        // both have the previous group available here.
        let dashboard = DashboardStore.shared
        groupCancellable = dashboard.$focus.removeDuplicates().dropFirst().sink { [weak self] next in
            self?.model.changeGroup(from: dashboard.focus, to: next, book: dashboard.book,
                                    widgets: UsageOrchestrator.shared.widgets)
        }

        // Window frame follows notch/canvas only — never compact↔expanded `size`.
        // (Resizing NSWindow on hover is what made the notch walk sideways.)
        sizeCancellable = model.$notch
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self, !self.isFollowTransitioning else { return }
                self.pinCanvas(animate: false)
            }
    }

    func show() {
        reseat(animate: false)
        window.alphaValue = 1
        window.orderFrontRegardless()
        observeScreenChanges()
        observeSpaceChanges()
        observeTargetDisplayChanges()
        observeDragActive()
        observeKeyRequests()
        observeMotionConditions()
        observeFocus()
        installMouseTracking()
    }

    deinit {
        for observer in observers { observer.center.removeObserver(observer.token) }
        spaceRevealTask?.cancel()
        followCandidateTask?.cancel()
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
    }

    private func observe(
        _ name: Notification.Name,
        in center: NotificationCenter = .default,
        object: Any? = nil,
        _ act: @escaping @MainActor (IslandWindowController, Notification) -> Void
    ) {
        let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
            Task { @MainActor in if let self { act(self, note) } }
        }
        observers.append((center, token))
    }

    private func observeDragActive() {
        observe(.dashIslandDragActive) {
            $0.dragActive = $1.isOn
            $0.updateMouseEventPassthrough()
        }
    }

    private func observeKeyRequests() {
        observe(.dashIslandRequestKey) { island, _ in
            // Don't steal focus from prefs / dialog mid-edit.
            if DashboardNavigation.shared.settings != nil { return }
            if IslandDialogController.shared.isOpen { return }
            if IslandDialogController.shared.isProgressOpen { return }
            // Accessory apps need a real activation for Menu / contextMenu to open.
            NSApp.activate(ignoringOtherApps: true)
            island.window.makeKeyAndOrderFront(nil)
            island.window.ignoresMouseEvents = false
        }
    }

    /// Pause decoration nobody can see (occluded window, sleeping displays) and in Low Power Mode.
    private func observeMotionConditions() {
        observe(NSWindow.didChangeOcclusionStateNotification, object: window) { island, _ in island.updateWindowHidden() }
        observe(.NSProcessInfoPowerStateDidChange) { island, _ in
            island.model.setLowPower(ProcessInfo.processInfo.isLowPowerModeEnabled)
        }
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            observe(name, in: NSWorkspace.shared.notificationCenter) { island, _ in
                island.screensAsleep = asleep
                island.updateWindowHidden()
            }
        }
        updateWindowHidden()
    }

    private func updateWindowHidden() {
        model.setWindowHidden(screensAsleep || !window.occlusionState.contains(.visible))
    }

    /// Remember who had focus before we became active; give it back on pointer collapse.
    private func observeFocus() {
        let own = NSRunningApplication.current.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != own {
            lastOtherApp = front
        }
        observe(NSWorkspace.didActivateApplicationNotification, in: NSWorkspace.shared.notificationCenter) { island, note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let app, app.processIdentifier != own else { return }
            island.lastOtherApp = app
        }
        observe(NSApplication.didBecomeActiveNotification) { island, _ in island.focusReturnApp = island.lastOtherApp }
        observe(NSApplication.didResignActiveNotification) { island, _ in island.focusReturnApp = nil }
        observe(.dashIslandPointerCollapsed) { island, _ in island.returnFocus() }
    }

    /// Collapse after a click left us active with no window of ours in use:
    /// the previous app gets keyboard focus back.
    private func returnFocus() {
        guard NSApp.isActive,
              NSApp.keyWindow == nil || NSApp.keyWindow === window,
              let app = focusReturnApp, !app.isTerminated
        else { return }
        focusReturnApp = nil
        app.activate(options: [])
        Log.window.debug("focus returned on collapse")
    }

    private func observeScreenChanges() {
        observe(NSApplication.didChangeScreenParametersNotification) { island, _ in
            island.lastPointerScreenFrame = nil
            island.reseat(animate: false)
        }
    }

    private func observeTargetDisplayChanges() {
        observe(.dashIslandTargetDisplayChanged) { island, _ in island.handleTargetDisplayChanged() }
    }

    private func handleTargetDisplayChanged() {
        // Follow-cursor hops: tuck up off the old screen, then drop onto the new one.
        // Sliding diagonally across the desktop feels noisy.
        if case .followCursor = TargetDisplayStore.shared.choice {
            transitionFollowCursorDisplay()
            return
        }
        reseat(animate: true)
    }

    /// Exit upward on the current monitor, reappear from above on the target.
    ///
    /// Important: do **not** collapse UI first — that fights the hop (size spring
    /// + frame animation). Exit with whatever frame is on screen, tuck compact
    /// only while off-screen, then drop in clean.
    private func transitionFollowCursorDisplay() {
        guard !isFollowTransitioning else { return }
        guard let targetScreen = DisplayInfo.currentScreen() else {
            reseat(animate: false)
            return
        }

        // Already sitting on the target display — just re-seat (no hop).
        let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
        if targetScreen.frame.contains(center) {
            reseat(animate: true)
            return
        }

        isFollowTransitioning = true

        let from = window.frame
        let oldScreen = NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.first { $0.frame.intersects(from) }
        // Fully above the old screen top (AppKit y increases upward).
        let exitY = (oldScreen?.frame.maxY ?? from.maxY) + 2
        let exitRect = NSRect(x: from.origin.x, y: exitY, width: from.width, height: from.height)

        animateWindow(Self.followExitDuration, .easeIn, { window in
            // One motion only: whole window slides up + fades. No layout morph.
            window.setFrame(exitRect, display: true)
            window.alphaValue = 0
        }, completion: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // Off-screen: snap to compact so the re-entry is the small pill.
                self.model.setState(.compact)
                self.refreshNotchGeometry()
                guard let screen = DisplayInfo.currentScreen() else {
                    self.isFollowTransitioning = false
                    self.window.alphaValue = 1
                    self.pinCanvas(animate: false)
                    return
                }
                let seated = self.canvasFrame(on: screen)
                let park = seated.offsetBy(dx: 0, dy: seated.height + 2)
                self.window.setFrame(park, display: true)
                self.window.orderFrontRegardless()

                self.animateWindow(Self.followEnterDuration, .easeOut, { window in
                    window.setFrame(seated, display: true)
                    window.alphaValue = 1
                }, completion: { [weak self] in
                    Task { @MainActor in
                        self?.isFollowTransitioning = false
                        // Seat final canvas without a second spring fight.
                        self?.pinCanvas(animate: false)
                        self?.updateMouseEventPassthrough()
                    }
                })
            }
        })
    }

    /// Soft-hide when the user swipes desktops, then reappear compact on the new space.
    private func observeSpaceChanges() {
        observe(NSWorkspace.activeSpaceDidChangeNotification, in: NSWorkspace.shared.notificationCenter) { island, _ in
            island.handleActiveSpaceDidChange()
        }
    }

    private func handleActiveSpaceDidChange() {
        spaceRevealTask?.cancel()
        // Activating an app from the old space would swipe the user back there.
        focusReturnApp = nil

        // Drop expanded chrome immediately — never carry a wide panel across spaces.
        model.setState(.compact)

        // Fade out (notification fires when the switch settles; still softens the pop).
        animateWindow(0.12, .easeIn, { $0.alphaValue = 0 })

        spaceRevealTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }

            reseat(animate: false)
            window.orderFrontRegardless()
            animateWindow(0.22, .easeOut, { $0.alphaValue = 1 })
        }
    }

    /// `change` gets the window's animator.
    private func animateWindow(
        _ duration: TimeInterval,
        _ curve: CAMediaTimingFunctionName,
        _ change: (NSWindow) -> Void,
        completion: (@Sendable () -> Void)? = nil
    ) {
        // Two-arg form is synchronous (single-arg overload is async on newer SDKs).
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: curve)
            change(window.animator())
        }, completionHandler: completion)
    }

    /// Read the notch of the current display again, then sit on it.
    private func reseat(animate: Bool) {
        refreshNotchGeometry()
        pinCanvas(animate: animate)
    }

    private func refreshNotchGeometry() {
        let screen = DisplayInfo.currentScreen()
        let next = NotchInfo.detect(from: screen)
        // Space swipes refresh often; log only real geometry changes.
        if next != model.notch {
            Log.window.debug(
                "notch refresh width=\(next.width) height=\(next.height) minX=\(next.screenMinX.map { String(format: "%.1f", $0) } ?? "nil") screen=\(screen?.localizedName ?? "?")"
            )
        }
        model.updateNotch(next)
        refreshCompactPresence(on: screen)
    }

    /// Non-notch display in a full-screen space: the handle would float over the
    /// app's content, so hide it (and its hit area) until the space changes back.
    /// Notch displays keep the pill — full-screen content sits below the notch there.
    private func refreshCompactPresence(on screen: NSScreen?) {
        guard !model.notch.hasNotch, let screen else {
            model.setCompactHidden(false)
            return
        }
        let own = NSRunningApplication.current.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        // Bounds and layer only — never window names.
        let bounds: [CGRect] = windows.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? pid_t) != own,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: dict as CFDictionary)
        }
        let hidden = IslandGeometry.hasFullScreenWindow(
            screenFrame: screen.frame,
            primaryScreenHeight: NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY,
            windowBounds: bounds
        )
        if hidden != model.compactHidden {
            Log.window.debug("compact hidden=\(hidden) reason=fullscreen")
        }
        model.setCompactHidden(hidden)
    }

    /// Pin the fixed canvas window to the physical notch center.
    /// Never called for compact↔expanded — only screen/notch/display changes.
    private func pinCanvas(animate: Bool) {
        guard !isFollowTransitioning else { return }
        guard let screen = DisplayInfo.currentScreen() else { return }

        let end = canvasFrame(on: screen)
        if animate {
            animateWindow(0.22, .easeInEaseOut, { $0.setFrame(end, display: true) })
        } else {
            window.setFrame(end, display: true)
        }
    }

    private func canvasFrame(on screen: NSScreen) -> NSRect {
        let size = model.canvasSize
        return NSRect(x: model.notch.windowOriginX(windowWidth: size.width), y: screen.frame.maxY - size.height,
                      width: size.width, height: size.height)
    }

    private func installMouseTracking() {
        // 60–120 moves/s: run inline on the main thread instead of a Task each.
        // AppKit does not document the monitor thread, so hop rather than trap.
        let handler: (NSEvent) -> Void = { [weak self] _ in
            guard Thread.isMainThread else {
                Task { @MainActor in self?.handleMouseMoved() }
                return
            }
            MainActor.assumeIsolated { self?.handleMouseMoved() }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: handler)
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
            handler(event)
            return event
        }
        updateMouseEventPassthrough()
    }

    private func handleMouseMoved() {
        updateMouseEventPassthrough()
        noteMouseMovedForFollowCursor()
    }

    private func handleScrollWheel(_ event: NSEvent) -> Bool {
        // Exclude the transparent drag canvas and the hover strip below the gauges.
        let width = model.hitSize.width
        let body = NSRect(x: (window.frame.width - width) / 2, y: window.frame.height - model.blackHeight,
                          width: width, height: model.blackHeight)
        let dashboard = DashboardStore.shared
        let enabled = !window.ignoresMouseEvents && window.alphaValue > 0.05 && !isFollowTransitioning
            && !model.windowHidden && !dragActive && NSEvent.pressedMouseButtons == 0
            && !dashboard.readError && dashboard.book.folders.count >= 2 && !dashboard.book.profiles.isEmpty
            && event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty
            && IslandGeometry.pointer(event.locationInWindow, isOn: body)
        let result = groupScroll.handle(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
            precise: event.hasPreciseScrollingDeltas, phase: event.phase, momentum: event.momentumPhase,
            time: event.timestamp, enabled: enabled)
        switch result {
        case .forward: return false
        case .consume: return true
        case .move(let direction):
            if let id = dashboard.book.islandGroup(
                from: dashboard.focus, direction: direction, widgets: UsageOrchestrator.shared.widgets
            ) {
                dashboard.focus = id
            }
            return true
        }
    }

    private func updateMouseEventPassthrough() {
        // Fully transparent during space handoff — never steal clicks mid-swipe.
        guard window.alphaValue > 0.05 else {
            window.ignoresMouseEvents = true
            return
        }
        // During widget drag the finger often leaves the black body (remove zone /
        // slot edges). If we ignore events there, DragGesture freezes.
        if dragActive {
            window.ignoresMouseEvents = false
            return
        }
        let mouse = NSEvent.mouseLocation
        let wf = window.frame
        // Black body only — never the full canvas / drag-bleed footprint.
        let hitSize = model.hitSize
        let hit = NSRect(
            x: wf.midX - hitSize.width * 0.5,
            y: wf.maxY - hitSize.height,
            width: hitSize.width,
            height: hitSize.height
        ).insetBy(dx: -1, dy: -1)
        let inside = hit.contains(mouse)
        // SwiftUI can miss mouseExited once the transparent window starts passing
        // events through. Use the same screen rect for both hover and passthrough.
        if inside != pointerInside {
            pointerInside = inside
            NotificationCenter.default.post(.dashIslandPointerInsideChanged, inside)
        }
        window.ignoresMouseEvents = !inside
    }

    // MARK: - Follow cursor display

    /// Cheap: only schedules work when the mouse is on a *different* display.
    private func noteMouseMovedForFollowCursor() {
        guard case .followCursor = TargetDisplayStore.shared.choice else {
            lastPointerScreenFrame = nil
            dropFollowCandidate()
            return
        }
        // Don't thrash during space transitions, hops, or widget drags.
        guard window.alphaValue > 0.05, !dragActive, !isFollowTransitioning else { return }

        // Most moves stay on one display: skip the per-screen UUID lookup until
        // the pointer leaves the display it was last resolved on.
        if let frame = lastPointerScreenFrame, IslandGeometry.pointer(NSEvent.mouseLocation, isOn: frame) { return }
        guard let under = DisplayInfo.infoContainingMouse() else { return }
        lastPointerScreenFrame = under.screen.frame
        let live = TargetDisplayStore.shared.followLiveStableID
        if under.stableID == live {
            // Settled — clear any pending switch.
            dropFollowCandidate()
            return
        }

        // Already waiting on this candidate.
        if followCandidateStableID == under.stableID { return }

        followCandidateStableID = under.stableID
        followCandidateTask?.cancel()
        let candidateID = under.stableID
        followCandidateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.followHysteresisNs)
            guard let self, !Task.isCancelled else { return }
            guard case .followCursor = TargetDisplayStore.shared.choice else { return }
            // Mouse must still be on the candidate display.
            guard let still = DisplayInfo.infoContainingMouse(),
                  still.stableID == candidateID
            else {
                self.followCandidateStableID = nil
                // The cache still names the candidate; without this reset the
                // fast path never looks up the display again while the pointer stays.
                self.lastPointerScreenFrame = nil
                return
            }
            TargetDisplayStore.shared.setFollowLive(stableID: still.stableID)
            self.followCandidateStableID = nil
            // `setFollowLive` posts target-display-changed → refresh + animate.
        }
    }

    private func dropFollowCandidate() {
        followCandidateTask?.cancel()
        followCandidateTask = nil
        followCandidateStableID = nil
    }
}

final class IslandHostingView: NSHostingView<IslandRootView> {
    // Opening details makes another window key. Keep the next widget click
    // actionable instead of consuming it only to activate the island.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
