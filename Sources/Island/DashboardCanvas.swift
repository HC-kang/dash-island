import SwiftUI

/// Render charts and dials directly into a transparent bitmap. SwiftUI's
/// Canvas can allocate a large graphics working set even inside ImageRenderer.
struct DashboardCanvas: View {
    @Environment(\.displayScale) private var scale
    let draw: @MainActor (CGContext, CGSize) -> Void

    init(draw: @escaping @MainActor (CGContext, CGSize) -> Void) {
        self.draw = draw
    }

    var body: some View {
        GeometryReader { proxy in
            #if ISLAND_RESIDENT
            if Self.useNative && proxy.size.width * proxy.size.height * scale * scale <= 4_194_304
                && max(proxy.size.width, proxy.size.height) * scale <= 8192 {
                NativePlot(draw: draw)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                image(proxy.size)
            }
            #else
            image(proxy.size)
            #endif
        }
    }

    #if ISLAND_RESIDENT
    #if ISLAND_COMPARE
    static let useNative = CommandLine.arguments.contains("--native")
    #else
    static let useNative = true
    #endif
    #endif

    @ViewBuilder private func image(_ size: CGSize) -> some View {
        if let image = bitmap(size) {
            Image(decorative: image, scale: scale).resizable()
        }
    }

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    private func bitmap(_ size: CGSize) -> CGImage? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        // Preserve Retina detail for normal plots. Limit oversized windows
        // by both dimensions and total pixels, without dropping the chart.
        let density = min(scale, 8192 / max(size.width, size.height),
                          sqrt(4_194_304 / (size.width * size.height)))
        let w = ceil(size.width * density), h = ceil(size.height * density)
        guard w > 0, h > 0,
              let context = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: Self.space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: h)
        context.scaleBy(x: w / size.width, y: -h / size.height)
        draw(context, size)
        return context.makeImage()
    }

    static func gradient(_ colors: [Color]) -> CGGradient? {
        CGGradient(colorsSpace: space, colors: colors.map { NSColor($0).cgColor } as CFArray, locations: nil)
    }
}

#if ISLAND_RESIDENT
/// Keep the exact drawing commands, text, gestures and animations of the
/// production views. Let AppKit provide the backing store for each plot.
private struct NativePlot: NSViewRepresentable {
    let draw: @MainActor (CGContext, CGSize) -> Void

    final class Plot: NSView {
        var paint: (@MainActor (CGContext, CGSize) -> Void)?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            guard !bounds.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.clear(dirtyRect)
            paint?(context, bounds.size)
        }
    }

    func makeNSView(context: Context) -> Plot {
        let view = Plot()
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .duringViewResize
        return view
    }
    func updateNSView(_ view: Plot, context: Context) {
        view.paint = draw
        view.needsDisplay = true
    }
}
#endif

extension CGContext {
    func stroke(_ path: Path, color: Color, width: CGFloat, cap: CGLineCap = .butt,
                join: CGLineJoin = .miter, dash: [CGFloat] = []) {
        setStrokeColor(NSColor(color).cgColor)
        setLineWidth(width)
        setLineCap(cap)
        setLineJoin(join)
        setLineDash(phase: 0, lengths: dash)
        addPath(path.cgPath)
        strokePath()
    }

    @MainActor func label(_ string: String, at point: CGPoint, anchor: UnitPoint, color: Color) {
        // AppKit text metrics and drawing must share the same flipped context.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: self, flipped: true)
        let label = NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor(color)
        ])
        let size = label.size()
        label.draw(at: CGPoint(x: point.x - anchor.x * size.width, y: point.y - anchor.y * size.height))
    }

    func fill(_ path: Path, color: Color) {
        setFillColor(NSColor(color).cgColor)
        addPath(path.cgPath)
        fillPath()
    }

    @MainActor func fill(_ path: Path, colors: [Color], from: CGPoint, to: CGPoint) {
        guard let gradient = DashboardCanvas.gradient(colors) else { return }
        saveGState()
        addPath(path.cgPath)
        clip()
        drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }
}
