#!/usr/bin/env bash
# Render regression: weekly/scoped rings must paint when the 5h ring is 0%,
# both at mount and when the values arrive after mount. Fake values, no provider calls.
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d)
trap 'rm -rf "$CHECK_DIR"' EXIT
cat > "$CHECK_DIR/Check.swift" <<'SWIFT'
import AppKit
import SwiftUI

@MainActor final class Inputs: ObservableObject {
    @Published var secondary: Double? = nil
    @Published var tertiary: Double? = nil
}
struct Probe: View {
    @ObservedObject var inputs: Inputs
    var body: some View {
        HStack(spacing: 0) {
            GaugeRingView(primaryFraction: 0, secondaryFraction: inputs.secondary, tertiaryFraction: inputs.tertiary,
                          centerPercent: 0, burnRatio: 0, tint: .claude, size: 96)
            GaugeRingView(primaryFraction: 0, secondaryFraction: 0.79, tertiaryFraction: 1,
                          centerPercent: 0, burnRatio: 0, tint: .claude, size: 96)
        }.frame(width: 192, height: 96).background(Color.black)
    }
}
@main enum Check {
    @MainActor static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let inputs = Inputs()
        let host = NSHostingView(rootView: Probe(inputs: inputs))
        let window = NSWindow(contentRect: NSRect(x: 40, y: 200, width: 192, height: 96),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        func settle(_ seconds: Double) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        // Sample the centerlines on the current 240-degree scale. A pixel
        // area threshold for a thick closed ring cannot measure these fine arcs.
        func coverage(_ x0: Int) -> [Int] {
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = Double(bitmap.pixelsWide) / 192
            return [29.1, 25.1].enumerated().map { index, radius in
                (0..<100).filter { step in
                    let angle = (150 + 2.4 * (Double(step) + 0.5)) * Double.pi / 180
                    let x = Int((Double(x0) + 48 + radius * cos(angle)) * scale)
                    let y = Int((48 + radius * sin(angle)) * scale)
                    let c = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    return index == 0
                        ? c.blueComponent > 0.4 && c.blueComponent > c.redComponent + 0.15
                        : c.redComponent > 0.5 && c.redComponent > c.blueComponent + 0.2
                }.count
            }
        }
        settle(0.5)
        let empty = coverage(0)
        let mounted = coverage(96)
        inputs.secondary = 0.79
        inputs.tertiary = 1
        settle(0.6)
        let late = coverage(0)
        print("Weekly and model arc coverage (%), empty \(empty), mounted \(mounted), late \(late)")
        guard empty == [0, 0], [mounted, late].allSatisfy({ (74...84).contains($0[0]) && $0[1] >= 95 }) else {
            print("FAIL: expected 79% weekly and 100% model coverage with 5h at 0%")
            exit(1)
        }
        print("PASS: rings paint with 5h at 0%")
        exit(0)
    }
}
SWIFT
# shellcheck source=scripts/check-build.sh
. scripts/check-build.sh
compile_check "$CHECK_DIR/Check.swift" "$CHECK_DIR/check"
env -u DASHISLAND_DEMO "$CHECK_DIR/check"
