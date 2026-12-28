import SwiftUI

/// Render charts and dials directly into a transparent bitmap. SwiftUI's
/// Canvas can allocate a large graphics working set even inside ImageRenderer.
struct DashboardCanvas: View {
    @Environment(\.displayScale) private var scale
    let draw: @MainActor (CGContext, CGSize) -> Void

    init(draw: @escaping @MainActor (CGContext, CGSize) -> Void) {
        self.draw = draw
    }

    #if ISLAND_COMPARE
    static var draws = 0
    static var nativeDraws = 0
    #if ISLAND_SPLIT
    static let useNative = true // both sides of the on-demand comparison, including the child
    #else
    static let useNative = CommandLine.arguments.contains("--native")
    #endif
    #elseif ISLAND_RESIDENT
    static let useNative = true
    #else
    static let useNative = false
    #endif

    var body: some View {
        GeometryReader { proxy in
            if let image = bitmap(proxy.size) {
                Image(decorative: image, scale: scale).resizable()
            }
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
        func render(in context: CGContext) {
            context.translateBy(x: 0, y: h)
            context.scaleBy(x: w / size.width, y: -h / size.height)
            draw(context, size)
        }
        #if ISLAND_COMPARE
        Self.draws += 1
        #endif
        #if ISLAND_RESIDENT
        // A separate NSView for each hand/face allocates a layer per view and
        // can miss redraws inside a scroll view. Use AppKit pixel storage only.
        if Self.useNative, w > 0, h > 0,
           let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w), pixelsHigh: Int(h),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: Int(w) * 4, bitsPerPixel: 32),
           let pixels = rep.bitmapData,
           let context = CGContext(data: pixels, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                   bytesPerRow: rep.bytesPerRow, space: Self.space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.clear(CGRect(x: 0, y: 0, width: w, height: h))
            render(in: context)
            context.flush()
            if let image = rep.cgImage?.copy(colorSpace: Self.space) {
                #if ISLAND_COMPARE
                Self.nativeDraws += 1
                #endif
                return image
            }
        }
        #endif
        guard w > 0, h > 0,
              let context = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: Self.space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        render(in: context)
        return context.makeImage()
    }

    static func gradient(_ colors: [Color]) -> CGGradient? {
        CGGradient(colorsSpace: space, colors: colors.map { NSColor($0).cgColor } as CFArray, locations: nil)
    }
}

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

    func line(from start: CGPoint, to end: CGPoint, color: Color, width: CGFloat,
              cap: CGLineCap = .butt, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        stroke(path, color: color, width: width, cap: cap, dash: dash)
    }

    func dot(_ center: CGPoint, radius: CGFloat, color: Color) {
        fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                    width: 2 * radius, height: 2 * radius)), color: color)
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
