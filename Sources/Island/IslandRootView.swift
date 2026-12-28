import AppKit
import SwiftUI

struct IslandRootView: View {
    @ObservedObject var model: IslandModel
    #if ISLAND_COMPACT
    var start: (() -> CompactIslandHost.Entry)? = nil
    #endif
    @ObservedObject private var accountStore = AccountStore.shared
    @ObservedObject private var orchestrator = UsageOrchestrator.shared
    @ObservedObject private var dashboard = DashboardStore.shared
    @ObservedObject private var preferences = PreferencesStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dialogOpen = false
    @State private var menuTracking = false
    @State private var statusPanelOpen = false
    @State private var detailsOpen = false
    @State private var dragActive = false
    @State private var pointerInside = false
    @State private var collapseTask: Task<Void, Never>?
    @State private var hoverExpandTask: Task<Void, Never>?
    /// Dwell before lazy network refresh on expand (avoids hover-flick burns).
    @State private var expandRefreshTask: Task<Void, Never>?
    /// Expanded chrome/content visibility — decoupled from `model.state` window size
    /// so the notch base never unmounts or “pops back in” after a size snap.
    @State private var showExpandedShell = false
    @State private var openingSweepFinished = false

    /// Match add-rail dwell philosophy — intentional expand, not mouse graze.
    private let expandRefreshDwellNs: UInt64 = 400_000_000
    /// Re-ask while the island stays open. `expandInterval` is the real gate.
    private let expandRefreshRepeatNs: UInt64 = 60_000_000_000
    /// Expanded shell tuck-away before window shrinks to compact.
    private let collapseShellNs: UInt64 = 140_000_000

    /// Dialogs, menus, status popover — keep island expanded.
    private var blockingOverlay: Bool {
        dialogOpen
            || menuTracking
            || statusPanelOpen
            || detailsOpen
            || dragActive
    }

    var body: some View {
        if #available(macOS 15.0, *) {
            // SwiftUI gestures also need to accept the click that activates this window.
            islandContent.allowsWindowActivationEvents()
        } else {
            islandContent
        }
    }

    private var islandContent: some View {
        // Layer order (bottom → top):
        // 1) Notch base — always mounted, always drawn (never if/else with expanded).
        // 2) Expanded shell — toggled via `showExpandedShell` so size can shrink *after* it leaves.
        //
        // NSWindow is a fixed canvas (`model.canvasSize`). Hover/hit only cover the
        // black body (`hitSize`) — not drag bleed or empty canvas — so nearby
        // menu-bar / desktop clicks are not stolen.
        ZStack(alignment: .top) {
            // Must not participate in expand/collapse animations — otherwise the
            // notch fill rides the size spring and looks like it bobs vertically.
            compactNotchBase
                .opacity(model.compactHidden ? 0 : 1)
                .allowsHitTesting(!showExpandedShell)
                .accessibilityHidden(showExpandedShell || model.compactHidden)
                .transaction { $0.animation = nil }
            // Drawn over the pill (one silhouette, one rim); clicks fall through to it.
            // They stay under the expanding body and only hide once it covers them, and
            // come back at once on collapse, so the black never breaks.
            if earsVisible {
                // Wings retract into the pill as the body grows, and slide back out
                // from behind it once the body has shrunk away.
                compactEars(reveal: showExpandedShell ? 0 : 1)
                    .animation(reduceMotion ? nil
                               : showExpandedShell ? .easeIn(duration: 0.22)
                               : .easeOut(duration: 0.32).delay(0.16),
                               value: showExpandedShell)
            }

            if model.state == .compact && !model.compactHidden && dashboard.book.folders.count > 1 {
                compactGroupFeedback
            }

            if showExpandedShell {
                // The black body grows out of the compact silhouette and shrinks back
                // into it: never faded, so the desktop never shows through mid-way.
                // Shadow and rim draw at the final size, so the mask would show
                // them only at the very end. They fade in once the body has
                // (nearly) grown and leave first on collapse.
                expandedShadow.transition(glowTransition)
                expandedChrome
                    .transition(reduceMotion ? .opacity : bodyReveal)
                expandedRim.transition(glowTransition)
                // Content is clipped by the same growing mask, so no widget floats over
                // the desktop outside the black while the body is still growing.
                expandedContent
                    .transition(reduceMotion ? .opacity : bodyReveal.combined(with: .opacity))
            }
        }
        .environment(\.islandTheme, preferences.islandTheme)
        .environment(\.islandMotion, motion)
        // Hover target = black body (not bleed). Outer frames only reserve canvas space.
        .frame(width: model.hitSize.width, height: model.hitSize.height, alignment: .top)
        .contentShape(Rectangle())
        .onSignal(.dashIslandPointerInsideChanged) { handleHover($0) }
        .frame(width: model.size.width, height: model.size.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(nil, value: model.size)
        .animation(nil, value: model.hitSize)
        .onAppear {
            syncExpandedItemCount()
            showExpandedShell = (model.state == .expanded)
            #if ISLAND_COMPACT
            if let entry = start?() {
                pointerInside = entry.inside
                dialogOpen = entry.dialog
                detailsOpen = entry.details
                if pointerInside || entry.click || blockingOverlay {
                    expandOpen()
                    if pointerInside { requestKeyOnLegacyOS() }
                    if !pointerInside && !blockingOverlay { scheduleCollapse() }
                }
            }
            #endif
        }
        #if ISLAND_COMPACT
        .onDisappear {
            collapseTask?.cancel()
            hoverExpandTask?.cancel()
            expandRefreshTask?.cancel()
        }
        #endif
        .onChange(of: accountStore.accounts.count) { _ in syncExpandedItemCount() }
        .onChange(of: widgets.map(\.id)) { _ in syncExpandedItemCount() }
        .onChange(of: dashboard.focus) { _ in syncExpandedItemCount() }
        .onChange(of: groupNeighbors(dashboard.focus).isEmpty) { _ in syncExpandedItemCount() }
        .task(id: showExpandedShell) {
            openingSweepFinished = false
            guard showExpandedShell else { return }
            do { try await Task.sleep(for: .seconds(MotionPolicy.openingSweep)) } catch { return }
            openingSweepFinished = true
        }
        .onChange(of: model.state) { newState in
            // External compact (e.g. follow-cursor hop) must drop the shell too.
            if newState == .compact {
                showExpandedShell = false
                expandRefreshTask?.cancel()
                expandRefreshTask = nil
            } else if newState == .expanded {
                revealShell()
                scheduleExpandRefresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dashIslandDialogOpenChanged)) { note in
            dialogOpen = (note.object as? Bool)
                ?? (IslandDialogController.shared.isOpen || IslandDialogController.shared.isProgressOpen)
            handleOverlayChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            menuTracking = true
            collapseTask?.cancel()
            expandOpen()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuTracking = false
            // Menu dismissed — collapse only if nothing else is holding us open.
            if !blockingOverlay {
                scheduleCollapse()
            }
        }
        .onSignal(.dashIslandStatusPanelOpenChanged) { statusPanelOpen = $0; handleOverlayChange() }
        .onSignal(.dashIslandDetailsOpenChanged) { detailsOpen = $0; handleOverlayChange() }
        .onSignal(.dashIslandDragActive) { dragActive = $0; handleOverlayChange() }
    }

    private func handleOverlayChange() {
        if blockingOverlay {
            collapseTask?.cancel()
            expandOpen()
        } else if !pointerInside && (model.state == .expanded || showExpandedShell) {
            scheduleCollapse()
        }
    }

    private func openPrefs() {
        UsageOverviewWindow.open(.settings)
    }

    private func syncExpandedItemCount() {
        model.setExpandedItemCount(showEmptyAdd ? 0 : widgets.count, grouped: dashboard.focus != nil,
                                   groupHints: !groupNeighbors(dashboard.focus).isEmpty)
    }

    private func groupNeighbors(_ id: UUID?) -> IslandGroupNeighbors {
        guard !DemoWidgets.isEnabled, !dashboard.readError else { return .init() }
        return dashboard.book.islandNeighbors(from: id, widgets: orchestrator.widgets)
    }

    // MARK: - Compact notch base (always on)

    /// Physical-notch cover only. Geometry from `notch` alone — never tracks
    /// expanded panel height, so hover in/out must not move it vertically.
    private var compactNotchBase: some View {
        let body = model.compactBody
        let radius = IslandGeometry.compactRadius(height: body.height)

        return ZStack {
            IslandShape(bottomRadius: radius)
                .fill(Color.black)
            compactRim(radius).opacity(earsVisible && !showExpandedShell ? 0 : 1)
        }
        .frame(width: body.width, height: body.height, alignment: .top)
        // Fill parent width only for centering; height stays notch-sized (not model.size.height).
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(IslandShape(bottomRadius: radius))
        .onTapGesture {
            collapseTask?.cancel()
            expandOpen()
        }
        .accessibilityLabel("Dash Island")
        .accessibilityHint(compactHint)
        .accessibilityValue(compactLabel)
    }

    private func compactRim(_ radius: CGFloat) -> some View {
        NotchRimGlow(
            bottomRadius: radius,
            accent: glance.rimColor(preferences),
            // Hidden under the expanded body while the shell is up.
            frameInterval: MotionPolicy.rimFrameInterval(
                motion,
                expanded: false,
                fetching: orchestrator.loading && !showExpandedShell && !model.compactHidden
            )
        )
    }

    // MARK: - Expanded

    private var slide: IslandGroupSlide? {
        guard motion.allowsMotion, model.groupSlide?.to == dashboard.focus else { return nil }
        return model.groupSlide
    }

    private var groupAnimation: Animation? {
        slide == nil ? nil : IslandGroupSlide.animation
    }

    private var expandedRadius: CGFloat {
        min(26, IslandGeometry.compactRadius(height: model.notch.height) + 8)
    }

    private var bodyReveal: AnyTransition {
        func step(_ progress: Double) -> IslandReveal {
            IslandReveal(progress: progress, start: model.compactBody,
                         end: CGSize(width: model.expandedContentWidth, height: model.blackHeight),
                         endRadius: expandedRadius)
        }
        return .modifier(active: step(0), identity: step(1))
    }

    /// Fit a layer to the black body. The root drops size animations, so the
    /// rail and a group change bring their own.
    private func onBody(_ layer: some View, below: CGFloat = 0) -> some View {
        layer
            .frame(width: model.expandedContentWidth, height: model.blackHeight + below, alignment: .top)
            .animation(AddRail.spring, value: model.addRailOpen)
            .animation(groupAnimation, value: model.expandedContentWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var expandedChrome: some View {
        onBody(IslandShape(bottomRadius: expandedRadius).fill(Color.black))
            .allowsHitTesting(false)
    }

    private var glowTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.18)),
            removal: .opacity.animation(.easeOut(duration: 0.08))
        )
    }

    /// Drop shadow under the body (a black copy of the shape carries it).
    private var expandedShadow: some View {
        onBody(
            IslandShape(bottomRadius: expandedRadius)
                .fill(Color.black)
                .shadow(color: .black.opacity(0.35), radius: 14, y: 5)
        )
        .allowsHitTesting(false)
    }

    private var expandedRim: some View {
        onBody(NotchRimGlow(
            bottomRadius: expandedRadius,
            lineWidth: 1.4,
            stops: NotchRimGlow.sweep(peak: 0.92, base: 0.24),
            period: MotionPolicy.openingSweep,
            accent: preferences.rimAccent.color,
            frameInterval: MotionPolicy.rimFrameInterval(motion, expanded: true, fetching: false)
        ))
        .allowsHitTesting(false)
    }

    private var expandedContent: some View {
        let hints = groupNeighbors(dashboard.focus)
        let rowHeight = model.showsGroupHints ? AccountWidget.cellHeight : IslandGeometry.expandedContentHeight
        // Tall enough for hang-below tips; black silhouette is only the top band.
        return onBody(VStack(spacing: 0) {
            NotchBandChrome(
                notchWidth: model.notch.width,
                notchHeight: model.notch.height,
                glance: accountStore.accounts.isEmpty ? nil : glance,
                slide: slide,
                previousGlance: slide.map { glance(in: $0.from) },
                previousWidth: slide.map { model.expandedWidth(for: widgets(in: $0.from).count, grouped: $0.from != nil) }
            ) {
                openPrefs()
            }

            if model.showsGroupHints { groupHint(.up, folder: hints.above) }
            IslandGroupPages(focus: dashboard.focus, slide: slide, height: rowHeight) {
                groupRow($0)
            }
            .frame(width: model.expandedContentWidth)
            .clipShape(GroupViewport(sliding: slide != nil, radius: model.showsGroupHints ? 0 : expandedRadius))
            if model.showsGroupHints { groupHint(.down, folder: hints.below) }
        }, below: IslandModel.tooltipHitPad)
    }

    private func groupHint(_ direction: IslandGroupScroll.Direction, folder: DashboardBook.Folder?) -> some View {
        let target = slide == nil && !dragActive ? folder : nil
        return ZStack {
            if let target {
                IslandGroupHint(direction: direction, folder: target, accent: dashboard.book.accent(target.id))
                    .id(target.id)
                    .transition(.opacity)
            }
        }
        .frame(height: IslandGeometry.groupHintHeight)
        .animation(motion.allowsMotion ? .easeOut(duration: 0.13) : nil, value: target?.id)
        .allowsHitTesting(false)
    }

    private func groupRow(_ id: UUID?) -> some View {
        let items = widgets(in: id)
        let add = id == nil && !DemoWidgets.isEnabled && !showEmptyAdd && accountStore.accounts.count < IslandModel.maxItems
        // Keep the layout of each page fixed while the black backdrop changes
        // width. A 4-account page must not turn into a ScrollView mid-slide.
        let width = model.expandedWidth(for: items.count, grouped: id != nil)
        return GaugeClusterView(
            widgets: items, accountCount: accountStore.accounts.count, showEmptyAdd: showEmptyAdd,
            showAdd: add, allowsEditing: id == nil, showsHoverTips: slide == nil,
            hoverTipGap: model.showsGroupHints ? IslandGeometry.groupHintHeight + 2 : AccountWidget.tipGap,
            panelBlackHeight: model.blackHeight,
            onAddRailExpandedChange: { open in
                guard dashboard.focus == id else { return }
                withAnimation(AddRail.spring) { model.setAddRailOpen(open) }
            }
        )
        .padding(.leading, IslandGeometry.contentPadLeading)
        .padding(.trailing, add ? IslandGeometry.rootPadTrailingWithAdd : IslandGeometry.contentPadTrailing)
        .padding(.top, model.showsGroupHints ? 0 : 2)
        .padding(.bottom, model.showsGroupHints ? 0 : 12)
        .frame(width: width, alignment: .top)
        .animation(AddRail.spring, value: model.addRailOpen)
    }

    private struct GroupViewport: Shape {
        let sliding: Bool
        let radius: CGFloat

        func path(in rect: CGRect) -> Path {
            // Let hover tips and lifted widgets extend past the body at rest.
            guard sliding else { return Path(rect.insetBy(dx: -IslandGeometry.dragBleed, dy: -IslandGeometry.dragBleed)) }
            return IslandShape(bottomRadius: radius).path(in: rect)
        }
    }

    private var motion: MotionPolicy.Conditions {
        MotionPolicy.Conditions(
            reduceMotion: reduceMotion,
            lowPower: model.lowPower,
            hidden: model.windowHidden,
            settled: showExpandedShell && openingSweepFinished
        )
    }

    private var compactLabel: String {
        if DemoWidgets.isEnabled { return "Demo" }
        if accountStore.accounts.isEmpty { return "Dash Island" }
        if let folder = dashboard.book.folder(dashboard.focus) {
            return folder.name + ", " + glance.accessibility
        }
        return glance.accessibility
    }

    private var compactHint: String {
        let hints = groupNeighbors(dashboard.focus)
        var parts = [String(localized: "Hover or click to show usage")]
        if let above = hints.above { parts.append(IslandGroupHint.description(.up, above.name)) }
        if let below = hints.below { parts.append(IslandGroupHint.description(.down, below.name)) }
        return parts.joined(separator: " ")
    }

    /// A physical notch can hide both compact labels. Roll the group name
    /// just below it without changing the hover area or taking pointer input.
    private var compactGroupFeedback: some View {
        let visible = model.showingGroupName
        let fade = visible ? Animation.easeOut(duration: 0.08) : .easeOut(duration: 0.16).delay(0.4)
        return IslandGroupPages(focus: dashboard.focus, slide: slide, height: 22) { id in
            let hints = groupNeighbors(id)
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: dashboard.book.icon(id)).fixedSize()
                    Text(verbatim: dashboard.book.groupName(id))
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(dashboard.book.accent(id))
                if !hints.isEmpty {
                    Color.white.opacity(0.23).frame(width: 1, height: 10)
                }
                if let above = hints.above {
                    IslandGroupHint(direction: .up, folder: above, accent: dashboard.book.accent(above.id), compact: true)
                }
                if let below = hints.below {
                    IslandGroupHint(direction: .down, folder: below, accent: dashboard.book.accent(below.id), compact: true)
                }
            }
            .padding(.horizontal, 6)
            .lineLimit(1)
        }
        .frame(width: max(144, min(178, model.notch.width - 8)))
        .background(.black)
        .clipShape(IslandShape(bottomRadius: 11))
        .offset(y: model.notch.height - 1)
        .opacity(visible ? 1 : 0)
        .animation(motion.allowsMotion ? fade : nil, value: visible)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - At a glance (compact rim + ears)

    private var glance: IslandGlance { glance(in: dashboard.focus) }

    private func glance(in group: UUID?) -> IslandGlance {
        IslandGlance.make(widgets: widgets(in: group), totalVendors: preferences.glanceTotalVendors)
    }

    private var earsVisible: Bool {
        preferences.glanceEarsMode.shows(hasNotch: model.notch.hasNotch)
            && !model.compactHidden && glance.leading != nil
    }

    /// Wings on both sides of the pill, drawn as one black silhouette with one rim.
    /// Both wings take the wider label's width, so the shape stays symmetric and the
    /// middle gap sits exactly on the pill. Visual only — clicks fall through.
    private func compactEars(reveal: Double) -> some View {
        let g = glance
        let body = model.compactBody
        let radius = IslandGeometry.compactRadius(height: body.height)
        let dot = g.color()
        let sizing = ZStack {
            earLabel(g.leading ?? "", dot: dot)
            earLabel(g.trailing ?? "", dot: nil)
        }.hidden()
        return HStack(spacing: 0) {
            ZStack(alignment: .trailing) {
                sizing
                if let leading = g.leading { earLabel(leading, dot: dot) }
            }
            .padding(.leading, IslandGeometry.earOuterPad).padding(.trailing, IslandGeometry.earInnerPad)
            Color.clear.frame(width: body.width)
            ZStack(alignment: .leading) {
                sizing
                if let trailing = g.trailing { earLabel(trailing, dot: nil) }
            }
            .padding(.leading, IslandGeometry.earInnerPad).padding(.trailing, IslandGeometry.earOuterPad)
        }
        .frame(height: body.height)
        .background {
            ZStack {
                IslandShape(bottomRadius: radius).fill(Color.black)
                compactRim(radius)
            }
        }
        .fixedSize()
        // Mask at the wings' own size (the compact root is only pill-wide).
        .modifier(WingReveal(progress: reveal, hiddenWidth: body.width, cornerRadius: radius))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func earLabel(_ text: String, dot: Color?) -> some View {
        HStack(spacing: Typography.glanceDotGap) {
            if let dot { Circle().fill(dot).frame(width: Typography.glanceDot, height: Typography.glanceDot) }
            Text(text)
                .font(Typography.glance)
                .foregroundStyle(.white.opacity(Typography.glanceOpacity))
                .lineLimit(1)
        }
        .frame(height: model.notch.height)
    }

    private var widgets: [WidgetViewModel] { widgets(in: dashboard.focus) }

    private func widgets(in id: UUID?) -> [WidgetViewModel] {
        DemoWidgets.isEnabled ? DemoWidgets.make() : dashboard.book.widgets(orchestrator.widgets, in: id)
    }

    private var showEmptyAdd: Bool {
        !DemoWidgets.isEnabled && accountStore.accounts.isEmpty
    }

    /// Hover expands after a short dwell and never activates the app: the
    /// frontmost app keeps keyboard focus. A click activates (AppKit does that),
    /// and clicks reach SwiftUI via `allowsWindowActivationEvents`.
    private func handleHover(_ hovering: Bool) {
        pointerInside = hovering
        hoverExpandTask?.cancel()
        hoverExpandTask = nil
        if hovering {
            collapseTask?.cancel()
            collapseTask = nil
            // Re-entry while still open (tips, collapse grace) must not wait.
            if model.state == .expanded {
                expandOpen()
                requestKeyOnLegacyOS()
                return
            }
            hoverExpandTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: IslandModel.hoverDwellNs)
                guard !Task.isCancelled, pointerInside else { return }
                expandOpen()
                requestKeyOnLegacyOS()
            }
        } else if !blockingOverlay {
            scheduleCollapse()
        }
    }

    /// macOS 13/14 lack `allowsWindowActivationEvents`: SwiftUI drops the click
    /// that activates the window, so keep the old hover activation there.
    private func requestKeyOnLegacyOS() {
        if #unavailable(macOS 15.0), !detailsOpen {
            NotificationCenter.default.post(name: .dashIslandRequestKey, object: nil)
        }
    }

    /// Expand drawing size (window stays put), then fade the shell in.
    private func expandOpen() {
        // Do NOT wrap setState in withAnimation — springs on `size` shift content.
        model.setState(.expanded)
        revealShell()
    }

    /// Shell fade only — size already applied without this animation.
    private func revealShell() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showExpandedShell = true }
    }

    /// 1) Tuck expanded shell up (notch base stays put).
    /// 2) Snap drawing size to compact (window canvas unchanged).
    private func scheduleCollapse() {
        collapseTask?.cancel()
        collapseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, !blockingOverlay, !pointerInside else { return }

            withAnimation(reduceMotion ? nil : .easeIn(duration: 0.14)) {
                showExpandedShell = false
            }
            if !reduceMotion { try? await Task.sleep(nanoseconds: collapseShellNs) }
            guard !Task.isCancelled, !blockingOverlay, !pointerInside else { return }
            guard model.state == .expanded else { return }
            model.setState(.compact)
            // Pointer left and nothing is open: hand focus back if a click took it.
            NotificationCenter.default.post(name: .dashIslandPointerCollapsed, object: nil)
        }
    }

    /// While expanded, keep asking the orchestrator for a lazy refresh.
    ///
    /// This used to fire once per compact→expanded transition, so watching the
    /// island for twenty minutes produced exactly one refresh. The orchestrator
    /// still debounces every call by `expandInterval`, so the extra ticks cost
    /// nothing when nothing is due. Collapse cancels the task.
    private func scheduleExpandRefresh() {
        expandRefreshTask?.cancel()
        expandRefreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: expandRefreshDwellNs)
            while !Task.isCancelled, model.state == .expanded {
                orchestrator.onIslandExpanded()
                try? await Task.sleep(nanoseconds: expandRefreshRepeatNs)
            }
        }
    }
}

/// Reveals the expanded black body through an island-shaped mask that grows from
/// the compact pill (`start`) to the full body (`end`), top-centered.
private struct IslandReveal: ViewModifier, Animatable {
    var progress: Double
    var start: CGSize
    var end: CGSize
    /// The body's own bottom radius, reached at progress 1 so dropping the
    /// mask changes nothing on screen.
    var endRadius: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = CGFloat(min(max(progress, 0), 1))
        let startRadius = IslandGeometry.compactRadius(height: start.height)
        let radius = startRadius + (endRadius - startRadius) * t
        let width = start.width + (end.width - start.width) * t
        let height = start.height + (end.height - start.height) * t
        return content.clipShape(RevealClip(width: width, height: height, radius: radius, open: t >= 0.999))
    }

    private struct RevealClip: Shape {
        let width: CGFloat
        let height: CGFloat
        let radius: CGFloat
        let open: Bool

        func path(in rect: CGRect) -> Path {
            // Allow tips and lifted widgets anywhere in the window after opening.
            if open {
                let pad = IslandGeometry.dragBleed
                return Path(rect.insetBy(dx: -pad, dy: -pad))
            }
            let frame = CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: height)
            return IslandShape(bottomRadius: radius).path(in: frame)
        }
    }
}

/// Horizontal reveal of the compact wings: at 0 only the pill-wide middle shows
/// (wings tucked behind the pill), at 1 the full width. Masks rather than scales,
/// so the labels never squash.
private struct WingReveal: ViewModifier, Animatable {
    var progress: Double
    var hiddenWidth: CGFloat
    /// Same bottom radius as the silhouette, so the moving edge stays rounded.
    var cornerRadius: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = CGFloat(min(max(progress, 0), 1))
        return content.mask {
            GeometryReader { g in
                IslandShape(bottomRadius: cornerRadius)
                    .frame(width: hiddenWidth + (max(g.size.width, hiddenWidth) - hiddenWidth) * t)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
