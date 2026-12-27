import SwiftUI

/// Hairline U-rim with a traveling highlight — light flowing along the edge.
struct NotchRimGlow: View {
    typealias Stop = (opacity: Double, location: Double)

    var bottomRadius: CGFloat
    /// Compact sits on the notch; expanded can be a hair softer.
    var lineWidth: CGFloat = Compact.lineWidth
    var stops: [Stop] = Compact.stops
    /// Full loop duration (seconds).
    var period: TimeInterval = Compact.period
    /// Highlight tint (defaults to white/silver).
    var accent: Color = .white
    /// Sweep frame interval from `MotionPolicy`; `nil` draws a still rim.
    var frameInterval: TimeInterval? = nil

    /// Still rim: highlight parked at the bottom center (peak stop 0.54 → 90°).
    static let restPhase = 0.96

    /// Opacity around the loop. Peak stops stay near full saturation so neon
    /// accents read hot, not washed.
    static func sweep(peak: Double, base: Double) -> [Stop] {
        [(base * 0.85, 0), (base, 0.32), (min(1, peak * 0.7), 0.46), (min(1, peak), 0.54),
         (min(1, peak * 0.7), 0.62), (base, 0.78), (base * 0.85, 1)]
    }

    /// The compact rim. The AppKit host draws the same one in layers.
    enum Compact {
        static let lineWidth: CGFloat = 1.35
        static let period: TimeInterval = 2.8
        static let stops: [Stop] = sweep(peak: 0.95, base: 0.28)
    }

    /// When the sweep started, so it departs from the parked highlight instead of
    /// jumping to a wall-clock phase.
    @State private var sweepStart = Date()

    var body: some View {
        Group {
            if let frameInterval {
                TimelineView(.animation(minimumInterval: frameInterval)) { context in
                    let elapsed = context.date.timeIntervalSince(sweepStart)
                    let phase = (Self.restPhase + elapsed / period).truncatingRemainder(dividingBy: 1)
                    rim(phase: phase)
                }
                .transition(.opacity)
            } else {
                rim(phase: Self.restPhase)
                    .transition(.opacity)
            }
        }
        // Stop and start cross-fade: the highlight never jumps to its parked spot.
        .animation(.easeInOut(duration: 0.35), value: frameInterval == nil)
        .onChange(of: frameInterval != nil) { moving in
            if moving { sweepStart = Date() }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func rim(phase: Double) -> some View {
        NotchRimPath(bottomRadius: bottomRadius)
            .stroke(
                flowingGradient(phase: phase),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )
    }

    /// Highlight band sweeps around the U via rotating angular stops.
    private func flowingGradient(phase: Double) -> AngularGradient {
        let start = Angle.degrees(phase * 360 - 90)
        return AngularGradient(
            gradient: Gradient(stops: stops.map { .init(color: accent.opacity($0.opacity), location: $0.location) }),
            center: .center,
            angle: start
        )
    }
}

private struct IslandMotionKey: EnvironmentKey {
    static let defaultValue = MotionPolicy.Conditions()
}

extension EnvironmentValues {
    /// Low Power / occlusion state of the island window (see `IslandModel`).
    /// Views OR in their own `accessibilityReduceMotion`.
    var islandMotion: MotionPolicy.Conditions {
        get { self[IslandMotionKey.self] }
        set { self[IslandMotionKey.self] = newValue }
    }
}
