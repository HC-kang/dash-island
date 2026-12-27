#!/usr/bin/env bash
# Isolated SwiftUI render regression; fake widgets, no provider calls or real account edits.
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d)
trap 'rm -rf "$CHECK_DIR"' EXIT
cat > "$CHECK_DIR/Check.swift" <<'SWIFT'
import AppKit
import SwiftUI

@MainActor final class Samples: ObservableObject {
    @Published var widgets: [WidgetViewModel]
    @Published var expected: [WidgetViewModel]
    @Published var visible = true
    var committed: [AccountID] = []
    init() {
        func widget(_ title: String, _ percent: Int) -> WidgetViewModel {
            WidgetViewModel(id: UUID(), title: title, vendorID: "test", tint: .codex,
                primaryFraction: Double(percent) / 100, secondaryFraction: nil,
                usedPrimaryFraction: Double(percent) / 100, centerPercent: percent,
                burnRatio: 0, hoverWindows: [], errorCaption: nil, isAwaitingFirstSample: false)
        }
        let a = widget("A", 12), b = widget("B", 87), c = widget("C", 45)
        widgets = [a, b, c]
        var updated = b
        updated.centerPercent = 73
        updated.primaryFraction = 0.73
        updated.usedPrimaryFraction = 0.73
        expected = [updated, a, c]
    }
}

struct Probe: View {
    @ObservedObject var samples: Samples
    var body: some View {
        if #available(macOS 15.0, *) {
            content.allowsWindowActivationEvents()
        } else {
            content
        }
    }
    private var content: some View {
        VStack(spacing: 0) {
            if samples.visible {
                GaugeClusterView(widgets: samples.widgets, onOrderCommitted: { samples.committed = $0 })
                    .frame(width: 324, height: 120)
            } else {
                Color.clear.frame(width: 324, height: 120)
            }
            GaugeClusterView(widgets: samples.expected, allowsEditing: false)
                .frame(width: 324, height: 120)
        }.background(Color.black)
    }
}

@main enum Check {
    @MainActor static func main() {
        setbuf(stdout, nil)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let samples = Samples()
        let host = NSHostingView(rootView: Probe(samples: samples))
        let window = BorderlessFloatingWindow(contentRect: NSRect(x: 40, y: 200, width: 324, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // Keep synthetic drags in this process, without taking keyboard focus.
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        // SwiftUI can still highlight the card under the physical pointer.
        // Move only this disposable window so both rows render at rest.
        func avoidPointer() {
            guard let screen = NSScreen.screens.first?.visibleFrame else { return }
            let p = NSEvent.mouseLocation
            window.setFrameOrigin(NSPoint(
                x: p.x < screen.midX ? screen.maxX - window.frame.width - 16 : screen.minX + 16,
                y: p.y < screen.midY ? screen.maxY - window.frame.height - 16 : screen.minY + 16))
        }
        avoidPointer()
        window.orderFrontRegardless()
        func settle(_ seconds: Double) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                while let event = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
                RunLoop.main.run(until: min(end, Date().addingTimeInterval(0.005)))
            }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        func capture(_ bitmap: NSBitmapImageRep) {
            if window.frame.contains(NSEvent.mouseLocation) {
                avoidPointer()
                settle(0.2) // AccountWidget's hover highlight fades over 0.12s.
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        func fail(_ message: String) -> Never {
            print("FAIL: " + message)
            exit(1)
        }
        settle(0.025)
        // Reorder and receive fresh usage during the initial 80ms reveal delay.
        samples.widgets = samples.expected
        settle(0.8) // Compare after AccountWidget's 0.6s usage animation.
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("No bitmap") }
        capture(bitmap)
        let scale = Double(bitmap.pixelsWide) / 324
        /// Mean color difference between the live row and the reference row below it,
        /// and how many reference pixels are bright enough to be text.
        func compareRows(x: Range<Int>, y: Range<Int>) -> (difference: Double, bright: Int) {
            var difference = 0.0, bright = 0
            for y in y {
                for x in x {
                    let a = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    let b = bitmap.colorAt(x: x, y: y + Int(120 * scale))!.usingColorSpace(.deviceRGB)!
                    difference += abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
                    if min(b.redComponent, b.greenComponent, b.blueComponent) > 0.7 { bright += 1 }
                }
            }
            return (difference / Double(x.count * y.count * 3), bright)
        }
        /// Keeps the render only on failure, at a path no parallel run shares.
        func failWithRender(_ message: String) -> Never {
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent("dash-widget-render-\(UUID().uuidString).png")
            try! bitmap.representation(using: .png, properties: [:])!.write(to: output)
            fail("\(message); \(output.path)")
        }
        let gauge = compareRows(x: Int(10 * scale)..<Int(90 * scale), y: Int(6 * scale)..<Int(86 * scale))
        print("Gauge render difference: \(gauge.difference); visible text pixels: \(gauge.bright)")
        guard gauge.bright > 20, gauge.difference < 0.004 else {
            failWithRender("reordered/updated gauge differs from the current-value reference")
        }
        print("PASS: reorder and fresh usage during reveal display the current account and values")

        var dragging = false
        let monitor = NotificationCenter.default.addObserver(forName: .dashIslandDragActive, object: nil, queue: .main) {
            dragging = ($0.object as? Bool) ?? false
        }
        defer { NotificationCenter.default.removeObserver(monitor) }
        func mouse(_ type: NSEvent.EventType, x: CGFloat) {
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 180), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            NSApp.postEvent(event, atStart: false)
            settle(0.03)
        }
        func startDrag(_ name: String, through points: [CGFloat] = [50, 65, 80]) {
            mouse(.leftMouseDown, x: points[0])
            for x in points.dropFirst() { mouse(.leftMouseDragged, x: x) }
            guard dragging else { fail("\(name) did not begin") }
        }
        /// The gesture must let go of the mouse, or the island stays stuck open.
        func expectReleased(after action: String) {
            guard !dragging else { fail("\(action) retained mouse capture") }
        }
        func addWidgets(_ titles: [String]) {
            for title in titles {
                var added = samples.widgets[2]
                added.id = UUID()
                added.title = title
                samples.widgets.append(added)
            }
        }
        startDrag("native drag")
        var replacement = samples.widgets[2]
        replacement.id = UUID()
        replacement.title = "D"
        samples.widgets[2] = replacement // membership changes while the gesture is active
        // Cross the centered-row / scrolling-row boundary during the same drag.
        addWidgets(["E", "F", "G"])
        settle(0.03)
        mouse(.leftMouseDragged, x: 162)
        mouse(.leftMouseUp, x: 162)
        expectReleased(after: "drop")
        samples.expected = [samples.widgets[1], samples.widgets[0]] + samples.widgets.dropFirst(2)
        guard samples.committed == samples.expected.map(\.id) else { fail("committed order lost concurrent changes") }
        settle(0.35)
        capture(bitmap)
        let row = compareRows(x: 0..<bitmap.pixelsWide, y: 0..<Int(120 * scale)).difference
        print("Dropped row render difference: \(row)")
        guard row < 0.004 else { failWithRender("drop lost concurrent changes") }
        startDrag("second drag")
        let removedID = samples.expected[0].id
        samples.widgets.removeAll { $0.id == removedID }
        settle(0.05)
        expectReleased(after: "removing dragged account")
        mouse(.leftMouseUp, x: 80)
        startDrag("third drag")
        samples.visible = false
        settle(0.05)
        expectReleased(after: "teardown")
        print("PASS: native drag retains concurrent changes; account removal and teardown release mouse capture")

        // Auto-scroll: park the dragged widget at a viewport edge; the row must scroll
        // under it so a single drag can reach slots that start off-screen.
        addWidgets(["H", "I"])
        samples.visible = true
        settle(0.3)
        let before = samples.widgets.map(\.id)
        precondition(before.count == 7)
        /// Holds the drag at `edge`, drops there and compares the committed order.
        func holdAndDrop(at edge: CGFloat, _ side: String, expected: [AccountID], _ failure: String) {
            mouse(.leftMouseDragged, x: edge)
            settle(1.6)
            mouse(.leftMouseUp, x: edge)
            settle(0.1)
            expectReleased(after: "\(side) auto-scroll drop")
            guard samples.committed == expected else {
                let titles = samples.committed.map { id in samples.widgets.first { $0.id == id }?.title ?? "?" }
                fail("\(side)-edge hold \(failure); got \(titles)")
            }
        }
        startDrag("right auto-scroll drag")
        holdAndDrop(at: 310, "right", expected: Array(before.dropFirst()) + [before[0]], "did not scroll to the last slot")
        // Row is now scrolled to the end; the moved widget sits in the last visible cell.
        startDrag("left auto-scroll drag", through: [272, 260, 245])
        holdAndDrop(at: 10, "left", expected: before, "did not scroll back to the first slot")
        window.orderOut(nil)
        print("PASS: holding a dragged widget at either viewport edge auto-scrolls the row")
    }
}
SWIFT
# shellcheck source=scripts/check-build.sh
. scripts/check-build.sh
compile_check "$CHECK_DIR/Check.swift" "$CHECK_DIR/check"
DASHISLAND_DEMO=1 "$CHECK_DIR/check"
