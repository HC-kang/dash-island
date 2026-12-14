import SwiftUI
import AppKit

/// Observe the actual viewport, including on macOS 13 where SwiftUI preferences
/// do not reliably cross an NSScrollView.
/// Watches clip-view scrolling and document resizing (usage rows load late).
struct ScrollCueProbe: NSViewRepresentable {
    let onChange: (NSScrollView) -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView(onChange: onChange) }
    func updateNSView(_ view: ProbeView, context: Context) { view.onChange = onChange }

    final class ProbeView: NSView {
        var onChange: (NSScrollView) -> Void
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping (NSScrollView) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard window != nil, let scroll = enclosingScrollView, let doc = scroll.documentView else { return }
            scroll.contentView.postsBoundsChangedNotifications = true
            doc.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            for (name, object) in [(NSView.boundsDidChangeNotification, scroll.contentView as NSView),
                                   (NSView.frameDidChangeNotification, doc)] {
                observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        private var pending = false
        private func report() {
            // Bounds and frame notifications can both arrive mid-layout.
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                guard self.window != nil, let scroll = self.enclosingScrollView else { return }
                self.onChange(scroll)
            }
        }
    }
}

/// Leave native wheel, trackpad, keyboard and drag behavior intact. Mouse
/// users can page through overflow without a persistent scrollbar gutter.
struct DashboardScroll<Content: View>: View {
    var axis: Axis = .vertical
    let surface: Color
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var edges: Edge.Set = []
    @State private var target = Target()
    private final class Target { weak var scroll: NSScrollView? }

    var body: some View {
        ScrollView(axis == .horizontal ? .horizontal : .vertical, showsIndicators: false) {
            content().background(ScrollCueProbe(onChange: observe))
        }
        .scrollIndicators(.never)
        .overlay(alignment: axis == .horizontal ? .leading : .top) {
            if edges.contains(axis == .horizontal ? .leading : .top) { cue(forward: false) }
        }
        .overlay(alignment: axis == .horizontal ? .trailing : .bottom) {
            if edges.contains(axis == .horizontal ? .trailing : .bottom) { cue(forward: true) }
        }
    }

    private func observe(_ scroll: NSScrollView) {
        target.scroll = scroll
        guard let doc = scroll.documentView else { return }
        let rect = scroll.documentVisibleRect
        var next: Edge.Set = []
        if axis == .horizontal {
            if rect.minX > doc.bounds.minX + 1 { next.insert(.leading) }
            if rect.maxX < doc.bounds.maxX - 1 { next.insert(.trailing) }
        } else {
            if rect.minY > doc.bounds.minY + 1 { next.insert(doc.isFlipped ? .top : .bottom) }
            if rect.maxY < doc.bounds.maxY - 1 { next.insert(doc.isFlipped ? .bottom : .top) }
        }
        if next != edges { edges = next }
    }

    private func page(forward: Bool) {
        guard let scroll = target.scroll, let doc = scroll.documentView else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        if axis == .horizontal {
            // Advance by whole cards, retaining one card for orientation.
            let pitch = DashboardRail.cardStride
            bounds.origin.x += (forward ? 1 : -1) * max(1, floor((bounds.width - 36) / pitch) - 1) * pitch
        } else {
            bounds.origin.y += (doc.isFlipped == forward ? 1 : -1) * max(1, bounds.height - 54)
        }
        let origin = clip.constrainBoundsRect(bounds).origin
        if reduceMotion {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        } else {
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.22
                clip.animator().setBoundsOrigin(origin)
            }
        }
    }

    private func cue(forward: Bool) -> some View {
        let across = axis == .horizontal
        let start: UnitPoint = across ? .leading : .top
        let end: UnitPoint = across ? .trailing : .bottom
        let label: LocalizedStringKey = across
            ? (forward ? "Show next accounts" : "Show previous accounts")
            : (forward ? "Scroll down one page" : "Scroll up one page")
        return ZStack {
            LinearGradient(colors: [surface.opacity(0), surface.opacity(0.98)],
                           startPoint: forward ? start : end, endPoint: forward ? end : start)
                .allowsHitTesting(false)
            Button { page(forward: forward) } label: {
                Image(systemName: across ? (forward ? "chevron.right" : "chevron.left")
                                         : (forward ? "chevron.compact.down" : "chevron.compact.up"))
                    .font(.system(size: across ? 12 : 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(across ? 0.9 : 0.83))
                    .frame(width: across ? 26 : 44, height: across ? 26 : 20)
                    .background(across ? Color(white: 0.14) : .clear, in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(Text(label)).help(Text(label))
        }
        .frame(width: across ? 38 : nil, height: across ? nil : 22)
    }
}
