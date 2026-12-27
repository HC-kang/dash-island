import Foundation

/// Pure island geometry (unit-testable). `IslandModel` and `NotchInfo` delegate here.
///
/// Two past regressions live in these numbers:
/// - The NSWindow is a fixed canvas that holds every expanded footprint, so
///   expand/collapse never resizes it (lateral drift).
/// - Hover hit covers the black body only, never drag bleed (hover hit tightened).
enum IslandGeometry {
    static let cellSize: CGFloat = 100
    static let cellGap: CGFloat = 12
    static let contentPadLeading: CGFloat = 14
    static let contentPadTrailing: CGFloat = 14
    /// Trailing when the add chevron is visible: the root's pad, then AddRail's own.
    static let rootPadTrailingWithAdd: CGFloat = 4
    static let addRailOuterPad: CGFloat = 6
    static let contentPadTrailingWithAdd = rootPadTrailingWithAdd + addRailOuterPad
    /// Gauges that fit the body at once; extra accounts scroll horizontally.
    static let maxVisibleSlots = 5
    static let minSlots = 3
    static let addChevronWidth: CGFloat = 16
    /// ~⅓ of a slot — narrow dashed add pocket.
    static let addRailWidth: CGFloat = 36
    /// Fits the gauge cell (gauge + title + caption slot) under the notch band.
    static let expandedContentHeight: CGFloat = 136
    static let groupHintHeight: CGFloat = 18
    static let accountHeight = cellSize + 20
    /// Reserve both edges while groups are available. Switching from the
    /// first to the last group must not move the accounts or the hover area.
    static func contentHeight(groupHints: Bool) -> CGFloat {
        groupHints ? accountHeight + 2 * groupHintHeight : expandedContentHeight
    }
    /// A selected group needs room beside the notch for the two buttons,
    /// a 45pt name, spacing and the status dot, even with a single account.
    static let groupWingWidth: CGFloat = 120
    /// Transparent buffer so lifted widgets, trash and hang-down tips draw past the body.
    static let dragBleed: CGFloat = 220
    static let compactRimPad: CGFloat = 3
    /// The black pill covers the notch by this much on each side and below.
    static let compactOutset: CGFloat = 1
    /// Free space around a label beside the compact notch.
    static let earOuterPad: CGFloat = 14
    static let earInnerPad: CGFloat = 12
    static let compactMinWidth: CGFloat = 80
    /// Strip under the expanded body that keeps hover while reaching a tip.
    static let expandedHitPad: CGFloat = 20

    /// Pointer hit test in AppKit global coordinates. A pointer pushed against
    /// the top of a display reports y == maxY, which `CGRect.contains` excludes.
    /// `NSMouseInRect` counts the top edge and drops the bottom one, so a shared
    /// edge belongs to exactly one display.
    static func pointer(_ point: CGPoint, isOn frame: CGRect) -> Bool {
        NSMouseInRect(point, frame, false)
    }

    static func menuBarHeight(
        safeTop: CGFloat,
        visibleFrameDelta: CGFloat,
        statusBarThickness: CGFloat
    ) -> CGFloat {
        let fromVisibleFrame = visibleFrameDelta - 1
        if fromVisibleFrame > 0 {
            return safeTop > 0 ? min(fromVisibleFrame, safeTop) : fromVisibleFrame
        }
        if safeTop > 0 { return safeTop }
        return statusBarThickness > 0 ? statusBarThickness : 24
    }

    /// Black-body width: keep enough room for notch controls, grow through `maxVisibleSlots`, then scrolls.
    static func expandedWidth(
        notchWidth: CGFloat,
        itemCount: Int,
        canAdd: Bool = false,
        addRailOpen: Bool = false,
        grouped: Bool = false
    ) -> CGFloat {
        let minimum = grouped ? notchWidth + 2 * groupWingWidth : notchWidth
        let padTrailing = canAdd ? contentPadTrailingWithAdd : contentPadTrailing
        let addW = canAdd ? (addChevronWidth + (addRailOpen ? addRailWidth : 0)) : 0
        if itemCount < minSlots {
            return max(minimum, notchWidth + 136, itemCount == 0 ? 342 : 312) + (addRailOpen ? addRailWidth : 0)
        }
        return CGFloat(IslandClusterLayout.islandBodyWidth(
            itemCount: itemCount,
            padTrailing: Double(padTrailing),
            addChrome: Double(addW),
            notchWidth: Double(minimum)
        ))
    }

    /// Drawn expanded footprint: black body plus bleed on both sides and below.
    static func expandedSize(bodyWidth: CGFloat, notchHeight: CGFloat, groupHints: Bool = false) -> CGSize {
        CGSize(
            width: bodyWidth + dragBleed * 2,
            height: notchHeight + contentHeight(groupHints: groupHints) + dragBleed
        )
    }

    /// Stable window size: the widest expanded footprint (5 slots + open add rail).
    static func canvasSize(notchWidth: CGFloat, notchHeight: CGFloat) -> CGSize {
        let widest = expandedWidth(
            notchWidth: notchWidth,
            itemCount: maxVisibleSlots,
            canAdd: true,
            addRailOpen: true,
            grouped: true
        )
        return expandedSize(bodyWidth: widest, notchHeight: notchHeight, groupHints: true)
    }

    /// Detail panel scroll cue: content still continues below the visible area.
    /// `contentBottom` is the content's maxY in the viewport's coordinates; a few
    /// points of slack keep the cue from flickering at the very end.
    static func hasMoreBelow(contentBottom: CGFloat, viewportHeight: CGFloat) -> Bool {
        contentBottom > viewportHeight + 6
    }

    /// Black body of the compact pill.
    static func compactBody(notchWidth: CGFloat, notchHeight: CGFloat) -> CGSize {
        CGSize(width: notchWidth + compactOutset * 2, height: notchHeight + compactOutset)
    }

    /// Bottom corner radius of a compact pill of this height.
    static func compactRadius(height: CGFloat) -> CGFloat { min(16, max(11, height * 0.40)) }

    /// Drawn compact footprint: the same pill with or without a physical notch
    /// (a 64x4 handle on non-notch displays was too easy to lose; see context.md).
    static func compactSize(notchWidth: CGFloat, notchHeight: CGFloat, hasNotch: Bool) -> CGSize {
        CGSize(
            width: max(notchWidth + compactRimPad * 2, compactMinWidth),
            height: notchHeight + compactRimPad
        )
    }

    /// Mouse hit: the compact footprint (none while hidden), or the expanded black
    /// body plus a short tip strip. Never the bleed — that would steal menu-bar clicks.
    static func hitSize(
        expanded: Bool,
        compactHidden: Bool,
        compact: CGSize,
        bodyWidth: CGFloat,
        notchHeight: CGFloat,
        groupHints: Bool = false
    ) -> CGSize {
        guard expanded else { return compactHidden ? .zero : compact }
        return CGSize(
            width: bodyWidth,
            height: notchHeight + contentHeight(groupHints: groupHints) + expandedHitPad
        )
    }

    /// A full-screen space covers the whole display with one ordinary window.
    /// `windowBounds`: CGWindowList bounds of layer-0 windows (global, top-left origin);
    /// `screenFrame`: Cocoa frame (bottom-left origin of the primary display).
    static func hasFullScreenWindow(
        screenFrame: CGRect,
        primaryScreenHeight: CGFloat,
        windowBounds: [CGRect]
    ) -> Bool {
        let target = CGRect(
            x: screenFrame.minX,
            y: primaryScreenHeight - screenFrame.maxY,
            width: screenFrame.width,
            height: screenFrame.height
        )
        return windowBounds.contains {
            abs($0.minX - target.minX) < 1 && abs($0.minY - target.minY) < 1
                && abs($0.width - target.width) < 1 && abs($0.height - target.height) < 1
        }
    }
}
