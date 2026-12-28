#if ISLAND_COMPACT
import AppKit
import Combine
import SwiftUI

/// The window and its screen coordinates stay fixed. Only the interactive
/// hierarchy is temporary. The AppKit surface owns the first hover/click.
@MainActor
final class CompactIslandHost: NSView {
    struct Entry {
        var inside = false
        var click = false
        var dialog = false
        var details = false
    }

    private let model: IslandModel
    private var entry = Entry()
    private var subscriptions = Set<AnyCancellable>()
    private var dwell: Task<Void, Never>?
    private var unload: Task<Void, Never>?
    private var interactive: IslandHostingView?
    private let rim = CALayer()
    private let sweep = CAGradientLayer()
    private let stroke = CAShapeLayer()
    private var glance = IslandGlance.make(accounts: [], now: Date())
    private var ears = false
    private var statusColor = NSColor.white
    private let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
    private var shape = CGRect.zero
    var mounted: Bool { interactive != nil }
    override var isFlipped: Bool { true }

    init(model: IslandModel) {
        self.model = model
        super.init(frame: CGRect(origin: .zero, size: model.canvasSize))
        wantsLayer = true
        layer?.masksToBounds = false
        rim.mask = stroke
        stroke.fillColor = nil
        stroke.strokeColor = NSColor.white.cgColor
        stroke.lineWidth = NotchRimGlow.Compact.lineWidth
        stroke.lineCap = .round
        sweep.type = .conic
        sweep.locations = NotchRimGlow.Compact.stops.map { NSNumber(value: $0.location) }
        sweep.startPoint = CGPoint(x: 0.5, y: 0.5)
        sweep.endPoint = CGPoint(x: 0.5, y: 0)
        rim.addSublayer(sweep)
        layer?.addSublayer(rim)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Dash Island")
        setAccessibilityHelp(String(localized: "Hover or click to show usage"))

        let sources = [model.objectWillChange, UsageOrchestrator.shared.objectWillChange,
                       DashboardStore.shared.objectWillChange, PreferencesStore.shared.objectWillChange,
                       AccountStore.shared.objectWillChange]
        Publishers.MergeMany(sources).debounce(for: .milliseconds(8), scheduler: RunLoop.main)
            .sink { [weak self] in self?.updateSurface() }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateSurface() }.store(in: &subscriptions)
        let center = NotificationCenter.default
        for name in [Notification.Name.dashIslandPointerInsideChanged,
                     .dashIslandDialogOpenChanged, .dashIslandDetailsOpenChanged] {
            center.publisher(for: name).sink { [weak self] n in
                self?.receive(name, n.isOn)
            }.store(in: &subscriptions)
        }
        model.$state.removeDuplicates().sink { [weak self] state in
            if state == .compact { self?.scheduleUnload() } else { self?.unload?.cancel() }
        }.store(in: &subscriptions)
        updateSurface()
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { _ = accessibilityPerformPress() }
    override func accessibilityPerformPress() -> Bool {
        guard !model.compactHidden else { return false }
        entry.click = true
        mount()
        return true
    }

    private func receive(_ name: Notification.Name, _ value: Bool) {
        switch name {
        case .dashIslandPointerInsideChanged:
            entry.inside = value
            dwell?.cancel()
            if !value { scheduleUnload(); return }
            unload?.cancel()
            guard !mounted else { return }
            dwell = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: IslandModel.hoverDwellNs) } catch { return }
                guard let self, entry.inside, !model.compactHidden else { return }
                mount()
            }
            return
        case .dashIslandDialogOpenChanged: entry.dialog = value
        case .dashIslandDetailsOpenChanged: entry.details = value
        default: return
        }
        if value { mount() } else { scheduleUnload() }
    }

    private func mount() {
        dwell?.cancel()
        unload?.cancel()
        guard !mounted, let window else { return }
        let host = IslandHostingView(rootView: IslandRootView(model: model, start: { [weak self] in
            self?.entry ?? Entry()
        }))
        interactive = host
        host.frame = bounds
        window.mount(host)
        host.layoutSubtreeIfNeeded()
        rim.isHidden = true
        sweep.removeAllAnimations()
        setAccessibilityElement(false)
        needsDisplay = true
    }

    private func scheduleUnload() {
        guard mounted else { return }
        unload?.cancel()
        unload = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard let self, model.state == .compact, !entry.inside,
                  !entry.dialog, !entry.details else { return }
            guard let window = interactive?.window else { return }
            frame = interactive?.frame ?? frame
            window.contentView = self
            interactive = nil
            entry.click = false
            updateSurface()
        }
    }

    override func layout() {
        super.layout()
        if !mounted { updateSurface() }
    }

    private func updateSurface() {
        guard !mounted else { return }
        let prefs = PreferencesStore.shared
        let usage = UsageOrchestrator.shared
        let store = DashboardStore.shared
        let demo = DemoWidgets.isEnabled
        let widgets = demo ? DemoWidgets.make() : store.book.widgets(usage.widgets, in: store.focus)
        let neighbors = store.book.islandNeighbors(from: store.focus, widgets: usage.widgets)
        model.setExpandedItemCount(widgets.count, grouped: store.focus != nil,
                                   groupHints: !demo && !store.readError && !neighbors.isEmpty)
        glance = IslandGlance.make(widgets: widgets, totalVendors: prefs.glanceTotalVendors)
        ears = prefs.glanceEarsMode.shows(hasNotch: model.notch.hasNotch) && glance.leading != nil
        setAccessibilityElement(!model.compactHidden)
        setAccessibilityValue(demo ? "Demo" : widgets.isEmpty ? "Dash Island" : glance.accessibility)
        needsDisplay = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        rim.isHidden = model.compactHidden
        if model.compactHidden { dwell?.cancel(); sweep.removeAllAnimations(); return }
        let wing = ears ? ceil(max(labelWidth(glance.leading) + Typography.glanceDot + Typography.glanceDotGap,
                                   labelWidth(glance.trailing)))
            + IslandGeometry.earOuterPad + IslandGeometry.earInnerPad : 0
        let body = model.compactBody
        let w = body.width + wing * 2
        shape = CGRect(x: bounds.midX - w / 2, y: 0, width: w, height: body.height)
        statusColor = NSColor(glance.color())
        let accent = NSColor(glance.rimColor(prefs))
        rim.frame = bounds
        stroke.frame = bounds
        stroke.path = NotchRimPath(bottomRadius: IslandGeometry.compactRadius(height: body.height)).path(in: shape).cgPath
        sweep.bounds = CGRect(x: 0, y: 0, width: w + 6, height: w + 6)
        sweep.position = CGPoint(x: shape.midX, y: shape.midY)
        sweep.colors = NotchRimGlow.Compact.stops.map { accent.withAlphaComponent($0.opacity).cgColor }
        let rest = (NotchRimGlow.restPhase - 1) * Double.pi * 2
        sweep.setAffineTransform(CGAffineTransform(rotationAngle: rest))
        let moving = MotionPolicy.rimFrameInterval(model.motion, expanded: false, fetching: usage.loading) != nil
        if moving && sweep.animation(forKey: "fetch") == nil {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = rest
            spin.toValue = rest + Double.pi * 2
            spin.duration = NotchRimGlow.Compact.period
            spin.repeatCount = .infinity
            sweep.add(spin, forKey: "fetch")
        } else if !moving { sweep.removeAnimation(forKey: "fetch") }
    }

    private func labelWidth(_ value: String?) -> CGFloat {
        ((value ?? "") as NSString).size(withAttributes: [.font: font]).width
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.clear(dirtyRect)
        guard !mounted, !model.compactHidden else { return }
        c.addPath(IslandShape(bottomRadius: IslandGeometry.compactRadius(height: shape.height)).path(in: shape).cgPath)
        c.setFillColor(NSColor.black.cgColor)
        c.fillPath()
        guard ears else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.white.withAlphaComponent(Typography.glanceOpacity)
        ]
        func label(_ text: String, x: CGFloat) {
            let str = text as NSString
            str.draw(at: CGPoint(x: x, y: floor(shape.midY - str.size(withAttributes: attrs).height / 2)),
                     withAttributes: attrs)
        }
        let gap = model.compactBody.width / 2 + IslandGeometry.earInnerPad
        if let left = glance.leading {
            let x = shape.midX - gap - labelWidth(left)
            let d = Typography.glanceDot
            c.setFillColor(statusColor.cgColor)
            c.fillEllipse(in: CGRect(x: x - Typography.glanceDotGap - d, y: shape.midY - d / 2, width: d, height: d))
            label(left, x: x)
        }
        if let right = glance.trailing { label(right, x: shape.midX + gap) }
    }
}
#endif
