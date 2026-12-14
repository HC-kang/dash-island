import SwiftUI

/// Text hierarchy shared by the notch and the dashboard rail.
enum DialText {
    static let account = Color(white: 0.91)
    static let detail = Color(red: 0.64, green: 0.69, blue: 0.75)
    static let period = Color(red: 0.56, green: 0.61, blue: 0.68)
}

/// Usage rings, outer speed ticks and a burn needle.
///
/// Geometry uses a 96-unit dial with concentric rings and a fixed hub at (48, 48).
/// - Speed ticks outside rings; rest 8:30 → cruise 1:00 → redline 3:30.
///
/// The outer arc follows the readout. Finer inner arcs are the other limits.
/// The independent speed scale stays outside the arcs.
struct GaugeRingView: View, Animatable {
    var primaryFraction: Double
    /// Estimated end of the primary ring between API samples. Drawn as a faint,
    /// hollow extension so an estimate never reads as a vendor measurement.
    var projectedPrimaryFraction: Double? = nil
    var secondaryFraction: Double?
    /// Optional third concentric ring (Fable / Codex model limit).
    var tertiaryFraction: Double? = nil
    var centerPercent: Int
    var burnRatio: Double
    var tint: VendorTint
    var size: CGFloat = 96
    /// Desyncs needle motion across widgets (≥0.2s).
    var phaseOffset: TimeInterval = 0
    var centerLabel: String? = nil
    var dashboard = false
    var activity: DialActivity = .quiet

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.islandMotion) private var islandMotion

    /// Interpolate measured arcs and the hand from the values already on screen.
    /// Never manufacture a zero reading when an optional limit disappears.
    typealias Pair = AnimatablePair<Double, Double>
    var animatableData: AnimatablePair<Pair, Pair> {
        get { .init(.init(primaryFraction, burnRatio), .init(secondaryFraction ?? 0, tertiaryFraction ?? 0)) }
        set {
            primaryFraction = newValue.first.first
            burnRatio = newValue.first.second
            if secondaryFraction != nil { secondaryFraction = newValue.second.first }
            if tertiaryFraction != nil { tertiaryFraction = newValue.second.second }
        }
    }

    private var brand: Color { tint.brandColor }
    private var steel: Color { Color(red: 0.46, green: 0.64, blue: 0.76) }
    /// Third visible limit.
    private var amber: Color { Color(red: 0.85, green: 0.70, blue: 0.44) }
    private static let burnRed = Color(red: 1, green: 0.39, blue: 0.31)
    private static let restNeedle = Color(white: 0.62)

    // The pivot and all arcs share the canvas center. Keep the digital
    // readout in the lower sector below both stops.
    private static let restAngle = 165.0
    private static let cruiseAngle = 300.0
    private static let limitAngle = 375.0

    /// Needle frames; `nil` = one static frame (rest, Reduce Motion, hidden, Low Power).
    private var frameInterval: TimeInterval? {
        if dashboard || activity == .quiet { return nil }
        var motion = islandMotion
        motion.reduceMotion = motion.reduceMotion || reduceMotion
        return MotionPolicy.gaugeFrameInterval(motion, burnRatio: burnRatio)
    }

    var body: some View {
        // Draw interpolated readings immediately, including the first frame.
        let rings = DrawnRings(
            primary: primaryFraction,
            projected: projectedPrimaryFraction,
            secondary: secondaryFraction,
            tertiary: tertiaryFraction
        )
        dial(rings: rings)
            .frame(width: size, height: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(centerPercent) percent")
    }

    private func dial(rings: DrawnRings) -> some View {
        let angle = Self.needleAngleDegrees(unit: BurnRate.needleUnit(ratio: burnRatio))
        let interval = frameInterval
        let joined = DashboardCanvas.useNative && interval == nil
        return ZStack {
            DashboardCanvas { context, canvasSize in
                let s = min(canvasSize.width, canvasSize.height)
                let c = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let scale = s / 96

                if activity != .quiet && burnRatio > 0.05 {
                    // Keep the light inside the dial. No blurred backing layer
                    // or extra animation clock, even with multiple active accounts.
                    let strength = BurnMotion.energy(ratio: burnRatio)
                    if let glow = DashboardCanvas.gradient([
                        Self.burnRed.opacity(0.045 + 0.075 * strength),
                        Self.burnRed.opacity(0.02 + 0.03 * strength), Self.burnRed.opacity(0)
                    ]) {
                        context.drawRadialGradient(glow, startCenter: c, startRadius: 0,
                                                   endCenter: c, endRadius: 39 * scale, options: [])
                    }
                }
                drawTicks(context: context, center: c, scale: scale)
                drawUsageRings(context: context, center: c, scale: scale, rings: rings)
                // Only a moving needle needs its own surface. Draw static
                // hands at the same pivot using the same animation samples.
                if joined {
                    drawNeedle(context: context, center: c, scale: scale, angle: angle)
                }
            }
            // Keep the dial and hand out of the timeline. During the opening
            // sweep only the transform changes, about the original center.
            let hand = DashboardCanvas { context, canvasSize in
                let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                drawNeedle(context: context, center: center, scale: min(canvasSize.width, canvasSize.height) / 96,
                           angle: angle)
            }
            if let frameInterval = interval {
                TimelineView(.animation(minimumInterval: frameInterval)) { timeline in
                    let jitter = BurnMotion.needleJitterDegrees(ratio: burnRatio, at: timeline.date, phaseOffset: phaseOffset)
                    let position = min(Self.limitAngle, max(Self.restAngle, angle + jitter * 0.45))
                    hand.rotationEffect(.degrees(position - angle))
                }
            } else if !joined {
                hand
            }

            // Keep the readout fixed even as the hand sweeps across the dial.
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(centerPercent)")
                    .modifier(NumericRoll(value: centerPercent))
                    .font(.system(size: size * (centerPercent >= 100 ? 0.15 : 0.198), weight: .semibold, design: .rounded))
                Text("%")
                    .font(.system(size: size * 0.108, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .frame(height: size * 0.20)
            .offset(y: size * 0.17)
            .allowsHitTesting(false)
            if let centerLabel {
                Text(centerLabel)
                    .font(.system(size: size * 0.116, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(DialText.period)
                    .frame(width: size * 0.49, height: size * 0.13)
                    .offset(y: size * 0.377)
                    .allowsHitTesting(false)
            }
        }
    }

    private struct DrawnRings: Equatable {
        var primary: Double
        var projected: Double?
        var secondary: Double?
        var tertiary: Double?
    }

    // MARK: - Drawing

    /// One engraved scale. The longer silver index marks sustainable pace.
    private func drawTicks(context: CGContext, center: CGPoint, scale: CGFloat) {
        var fine = Path(), major = Path()
        for index in 0...28 {
            let angle = Self.restAngle + Double(index) * 7.5
            let large = index % 4 == 2 || index == 0 || index == 28
            let start = point(center: center, angleDeg: angle, radius: (large ? 39.5 : 41.5) * scale)
            let end = point(center: center, angleDeg: angle, radius: 43.5 * scale)
            if angle == Self.cruiseAngle {
                strokeTick(context: context, center: center, angleDeg: angle,
                           innerR: 38.5 * scale, outerR: 44 * scale,
                           color: .white.opacity(0.9), width: 1.55 * scale)
            } else if large {
                major.move(to: start)
                major.addLine(to: end)
            } else {
                fine.move(to: start)
                fine.addLine(to: end)
            }
        }
        context.stroke(fine, color: .white.opacity(0.32), width: 0.85 * scale)
        context.stroke(major, color: .white.opacity(0.58), width: 1.15 * scale)
    }

    private func drawUsageRings(
        context: CGContext, center: CGPoint, scale: CGFloat, rings: DrawnRings
    ) {
        // Open the lower sector for the number and its period. Both ends of
        // every track use the same angles, including partial projections.
        func arc(_ radius: CGFloat, _ width: CGFloat, _ value: Double, _ color: Color) {
            strokeArc(context: context, center: center, radius: radius * scale, from: 0, to: 1,
                      color: .white.opacity(radius == 34 ? 0.115 : 0.065), lineWidth: width * scale)
            strokeArc(context: context, center: center, radius: radius * scale, from: 0, to: value,
                      color: color, lineWidth: width * scale)
        }
        let p = clamped(rings.primary)
        arc(34, 4.2, p, brand)
        if let projected = rings.projected {
            let q = clamped(projected)
            if abs(q - p) > 0.0005 {
                strokeArc(context: context, center: center, radius: 34 * scale,
                          from: min(p, q), to: max(p, q),
                          color: q < p ? Color.black.opacity(0.52) : brand.opacity(0.45),
                          lineWidth: 2 * scale, cap: .butt)
            }
        }
        if let secondary = rings.secondary { arc(29.1, 2.25, secondary, steel) }
        if let tertiary = rings.tertiary { arc(rings.secondary == nil ? 29.1 : 25.1, 1.8, tertiary, amber) }
    }

    private func drawNeedle(
        context: CGContext,
        center: CGPoint,
        scale: CGFloat,
        angle: Double
    ) {
        let tipR: CGFloat = 43.5 * scale
        let tip = point(center: center, angleDeg: angle, radius: tipR)
        // At rest a red needle read as an alarm; grey until there is real burn.
        let red = burnRatio < 0.05 ? Self.restNeedle : Self.burnRed
        let widthScale = BurnMotion.needleWidthScale(ratio: burnRatio)
        let dx = tip.x - center.x, dy = tip.y - center.y
        guard tipR > 0 else { return }
        let lit = activity != .quiet && burnRatio >= 0.05
        let halfWidth = (lit ? 1.55 : 1.13) * scale * CGFloat(widthScale)
        let nx = -dy / tipR * halfWidth, ny = dx / tipR * halfWidth
        var path = Path()
        path.move(to: CGPoint(x: center.x + nx, y: center.y + ny))
        path.addLine(to: CGPoint(x: tip.x + nx * 0.24, y: tip.y + ny * 0.24))
        path.addLine(to: CGPoint(x: tip.x - nx * 0.24, y: tip.y - ny * 0.24))
        path.addLine(to: CGPoint(x: center.x - nx, y: center.y - ny))
        path.closeSubpath()

        if lit {
            context.stroke(path, color: red.opacity(0.12), width: 3 * scale)
            context.fill(Path(ellipseIn: CGRect(x: tip.x - 2 * scale, y: tip.y - 2 * scale,
                                                width: 4 * scale, height: 4 * scale)), color: red)
        }
        context.stroke(path, color: .black.opacity(0.76), width: 1.35 * scale)
        context.fill(path, colors: [red, red, burnRatio < 0.05 ? .white.opacity(0.78) : Color(red: 1, green: 0.67, blue: 0.54)],
            from: center, to: tip)

        // A machined cap sits over the wide end of the hand.
        func disc(_ radius: CGFloat) -> Path {
            let r = radius * scale
            return Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        }
        context.fill(disc(4.0), color: .black.opacity(0.72))
        context.fill(disc(3.3), colors: [Color(white: 0.84), Color(white: 0.31)],
            from: CGPoint(x: center.x, y: center.y - 3.6 * scale),
            to: CGPoint(x: center.x, y: center.y + 3.6 * scale))
        context.fill(disc(2.5), color: Color(white: 0.10))
        context.fill(disc(1.5), color: red)
    }

    // MARK: - Helpers

    static func needleAngleDegrees(unit: Double) -> Double {
        let u = min(1, max(0, unit))
        if u <= 0.5 {
            return restAngle + 2 * u * (cruiseAngle - restAngle)
        }
        return cruiseAngle + 2 * (u - 0.5) * (limitAngle - cruiseAngle)
    }

    /// A 240° sweep leaves 120° between the ends of each arc.
    private func strokeArc(
        context: CGContext,
        center: CGPoint,
        radius: CGFloat,
        from: Double,
        to: Double,
        color: Color,
        lineWidth: CGFloat,
        cap: CGLineCap = .round
    ) {
        let a = clamped(from)
        let b = clamped(to)
        guard b > a else { return }
        var path = Path()
        path.addArc(
            center: center,
            radius: radius,
            startAngle: Angle.degrees(150 + 240 * a),
            endAngle: Angle.degrees(150 + 240 * b),
            clockwise: false
        )
        context.stroke(path, color: color, width: lineWidth, cap: cap)
    }

    private func strokeTick(
        context: CGContext,
        center: CGPoint,
        angleDeg: Double,
        innerR: CGFloat,
        outerR: CGFloat,
        color: Color,
        width: CGFloat
    ) {
        var path = Path()
        path.move(to: point(center: center, angleDeg: angleDeg, radius: innerR))
        path.addLine(to: point(center: center, angleDeg: angleDeg, radius: outerR))
        context.stroke(path, color: color, width: width, cap: .round)
    }

    private func point(center: CGPoint, angleDeg: Double, radius: CGFloat) -> CGPoint {
        let rad = angleDeg * .pi / 180
        return CGPoint(
            x: center.x + radius * CGFloat(cos(rad)),
            y: center.y + radius * CGFloat(sin(rad))
        )
    }

    private func clamped(_ value: Double) -> Double {
        min(1, max(0, value))
    }
}

// MARK: - Tint → brand color

extension VendorTint {
    /// Brand hue for outer usage ring + decorative marks.
    var brandColor: Color {
        self == .neutral ? Color(white: 0.75) : VendorLogoView.markTint(for: rawValue)
    }
}

/// Digits roll to a new reading (macOS 14+); older systems swap the text.
private struct NumericRoll: ViewModifier {
    var value: Int

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.contentTransition(.numericText(value: Double(value)))
        } else {
            content
        }
    }
}

struct DialActivityMark: View {
    let activity: DialActivity
    var body: some View {
        if activity != .quiet {
            Image(systemName: activity == .call ? "waveform" : "chart.line.uptrend.xyaxis")
                .font(.system(size: 11, weight: .bold))
                .modifier(ActivityInk())
                .frame(width: 18, height: 14)
                .accessibilityLabel(Text(activity.label ?? ""))
                .allowsHitTesting(false)
        }
    }
}

struct DialSurface: View {
    @Environment(\.islandTheme) private var theme
    let selected: Bool
    let highlighted: Bool
    let radius: CGFloat
    var activity: DialActivity = .quiet

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let base = theme.base.dial
        let lit = activity != .quiet
        let accent = theme.accent.color
        shape.fill(base)
            .overlay(shape.fill(LinearGradient(
                colors: [lit && !selected ? accent.opacity(highlighted ? 0.085 : 0.045) :
                            (selected ? accent : .white).opacity(selected ? 0.08 : highlighted ? 0.075 : 0.025),
                         .black.opacity(0.32)], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(selected ? accent.opacity(0.83) : lit ? accent.opacity(highlighted ? 0.46 : 0.28) : .white.opacity(highlighted ? 0.27 : 0.095),
                                        lineWidth: selected ? 1.5 : lit ? 0.85 : 0.65))
            .overlay(alignment: .top) {
                if lit {
                    Capsule().fill(accent).overlay(Capsule().fill(.white.opacity(0.16)))
                        .frame(width: 22, height: 2).padding(.top, 1)
                }
            }
    }
}
