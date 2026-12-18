// Render the Finder background at 1x and 2x. Match the icon centers in settings.py.
import AppKit

let canvas = CGSize(width: 640, height: 400)
let centers: [CGFloat] = [170, 470]
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func color(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255,
            green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func label(_ title: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat = 1) {
    let line = NSAttributedString(string: title, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor.white.withAlphaComponent(alpha)
    ])
    precondition(line.size().width < canvas.width - 40)
    line.draw(at: CGPoint(x: (canvas.width - line.size().width) / 2, y: canvas.height - y - line.size().height / 2))
}

func render(_ scale: Int) -> NSBitmapImageRep {
    let box = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640 * scale, pixelsHigh: 400 * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    box.size = canvas
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: box)
    let context = NSGraphicsContext.current!.cgContext
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    // Keep the rows behind both black and white Finder labels at a medium luminance.
    let base = CGGradient(colorsSpace: space,
                          colors: [0x101924, 0x344853, 0x617982, 0x617982, 0x243741, 0x121E29].map { color($0).cgColor } as CFArray,
                          locations: [0, 0.32, 0.58, 0.72, 0.84, 1])!
    context.drawLinearGradient(base, start: CGPoint(x: 0, y: 400), end: .zero, options: [])

    // A three-color gauge behind each icon, with an opening below for the filename.
    context.setLineCap(.round)
    for x in centers {
        let center = CGPoint(x: x, y: 210)
        for i in 0...54 {
            let angle = CGFloat(225 - 5 * i) * .pi / 180
            func point(_ r: CGFloat) -> CGPoint {
                CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            }
            let major = i.isMultiple(of: 3)
            let tint = i < 18 ? 0x8FE4CE : (i < 36 ? 0xC9DEFF : 0xFFAE82)
            context.setStrokeColor(color(tint, alpha: major ? 0.61 : 0.28).cgColor)
            context.setLineWidth(major ? 1.8 : 1)
            context.move(to: point(67))
            context.addLine(to: point(major ? 74 : 70))
            context.strokePath()
        }
    }

    let notch = NSBezierPath(roundedRect: NSRect(x: 264, y: 374, width: 112, height: 48), xRadius: 15, yRadius: 15)
    color(0xFF9869).setStroke()
    notch.lineWidth = 2
    notch.stroke()
    color(0x06090B).setFill()
    notch.fill()
    color(0x5BE2B4).setFill()
    NSBezierPath(ovalIn: NSRect(x: 355, y: 384, width: 5, height: 5)).fill()
    label("Dash Island", y: 69, size: 26, weight: .semibold)

    context.setStrokeColor(color(0xFFE1CB).cgColor)
    context.setLineWidth(4)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 278, y: 210))
    context.addLine(to: CGPoint(x: 362, y: 210))
    context.move(to: CGPoint(x: 347, y: 225))
    context.addLine(to: CGPoint(x: 362, y: 210))
    context.addLine(to: CGPoint(x: 347, y: 195))
    context.strokePath()

    label("Dash Island를 Applications 폴더로 끌어 놓으세요.", y: 327, size: 15, weight: .semibold)
    label("Drag Dash Island to the Applications folder.", y: 351, size: 13, weight: .regular, alpha: 0.86)
    return box
}

for scale in [1, 2] {
    let bitmap = render(scale)
    var contrast = Double.infinity
    for center in centers {
        for x in (Int(center) - 90) * scale..<(Int(center) + 90) * scale {
            for y in 246 * scale..<282 * scale {
                let pixel = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                func linear(_ value: CGFloat) -> Double {
                    value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                let light = 0.2126 * linear(pixel.redComponent) + 0.7152 * linear(pixel.greenComponent)
                    + 0.0722 * linear(pixel.blueComponent)
                contrast = min(contrast, (light + 0.05) / 0.05, 1.05 / (light + 0.05))
            }
        }
    }
    print(String(format: "Finder %dx minimum label contrast %.2f", scale, contrast))
    precondition(contrast >= 4, "Insufficient contrast in Finder")
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}
