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
        stroke.lineWidth = 1.35
        stroke.lineCap = .round
        sweep.type = .conic
        sweep.locations = [0, 0.32, 0.46, 0.54, 0.62, 0.78, 1]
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
                self?.receive(name, n.object as? Bool ?? false)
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
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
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
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        window.contentView = host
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
        let demo = DemoWidgets.isForced && AccountStore.shared.accounts.isEmpty
        let widgets = demo ? DemoWidgets.make() : usage.widgets.filter { w in
            store.focus == nil || store.book.folderID(for: w) == store.focus
        }
        let neighbors = store.book.islandNeighbors(from: store.focus, widgets: usage.widgets)
        model.setExpandedItemCount(widgets.count, grouped: store.focus != nil,
                                   groupHints: !demo && !store.readError && !neighbors.isEmpty)
        glance = IslandGlance.make(accounts: widgets.map(\.glanceAccount), now: Date(),
                                  totalVendors: Set(prefs.glanceTotalVendors))
        let notch = model.notch
        ears = prefs.glanceEarsMode.shows(hasNotch: notch.hasNotch) && glance.leading != nil
        setAccessibilityElement(!model.compactHidden)
        setAccessibilityValue(demo ? "Demo" : widgets.isEmpty ? "Dash Island" : glance.accessibility)
        needsDisplay = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        rim.isHidden = model.compactHidden
        if model.compactHidden { dwell?.cancel(); sweep.removeAllAnimations(); return }
        let wing = ears ? ceil(max(labelWidth(glance.leading) + Typography.glanceDot + 5,
                                   labelWidth(glance.trailing))) + 26 : 0
        let w = notch.width + 2 + wing * 2
        let h = notch.height + 1
        shape = CGRect(x: bounds.midX - w / 2, y: 0, width: w, height: h)
        let radius = min(16, max(11, h * 0.40))
        switch glance.level {
        case .normal: statusColor = NSColor(IslandColor.liveTeal)
        case .warning: statusColor = NSColor(srgbRed: 1, green: 0.72, blue: 0.20, alpha: 1)
        case .critical: statusColor = NSColor(srgbRed: 1, green: 0.32, blue: 0.30, alpha: 1)
        }
        let accent = prefs.glanceRim && glance.level != .normal ? statusColor : NSColor(prefs.rimAccent.color)
        rim.frame = bounds
        stroke.frame = bounds
        stroke.path = NotchRimPath(bottomRadius: radius).path(in: shape).cgPath
        sweep.bounds = CGRect(x: 0, y: 0, width: w + 6, height: w + 6)
        sweep.position = CGPoint(x: shape.midX, y: shape.midY)
        sweep.colors = [0.238, 0.28, 0.665, 0.95, 0.665, 0.28, 0.238].map { accent.withAlphaComponent($0).cgColor }
        let rest = -0.04 * Double.pi * 2
        sweep.setAffineTransform(CGAffineTransform(rotationAngle: rest))
        let motion = MotionPolicy.Conditions(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                             lowPower: model.lowPower, hidden: model.windowHidden)
        let moving = MotionPolicy.rimFrameInterval(motion, expanded: false, fetching: usage.loading) != nil
        if moving && sweep.animation(forKey: "fetch") == nil {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = rest
            spin.toValue = rest + Double.pi * 2
            spin.duration = 2.8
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
        c.addPath(IslandShape(bottomRadius: min(16, max(11, shape.height * 0.40))).path(in: shape).cgPath)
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
        let gap = (model.notch.width + 2) / 2 + 12
        if let left = glance.leading {
            let x = shape.midX - gap - labelWidth(left)
            let d = Typography.glanceDot
            c.setFillColor(statusColor.cgColor)
            c.fillEllipse(in: CGRect(x: x - 5 - d, y: shape.midY - d / 2, width: d, height: d))
            label(left, x: x)
        }
        if let right = glance.trailing { label(right, x: shape.midX + gap) }
    }
}
#endif
