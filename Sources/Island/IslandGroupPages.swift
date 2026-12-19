import SwiftUI

extension IslandGroupSlide {
    static let animation = Animation.timingCurve(0.25, 0.1, 0.22, 1, duration: duration)
}

/// A destination, never a wrap-around indicator. Keep the current group
/// visually distinct from the quieter names above and below the gauges.
struct IslandGroupHint: View {
    let direction: IslandGroupScroll.Direction
    let folder: DashboardBook.Folder
    let accent: Color
    var compact = false

    static func description(_ direction: IslandGroupScroll.Direction, _ name: String) -> String {
        direction == .up ? String(localized: "Scroll up for \(name)") : String(localized: "Scroll down for \(name)")
    }

    var body: some View {
        HStack(spacing: compact ? 3 : 4) {
            Image(systemName: direction == .up ? "chevron.up" : "chevron.down")
                .font(.system(size: compact ? 8 : 9, weight: .bold))
                .foregroundStyle(accent)
                .fixedSize()
            Text(verbatim: folder.name)
                .font(.system(size: compact ? 9 : 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.74))
                .lineLimit(1)
        }
        .frame(maxWidth: compact ? nil : 178)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.description(direction, folder.name))
    }
}

/// Keep each row's own scroll position as it leaves. Both rows travel exactly
/// one viewport, so the outgoing labels never cross the incoming dials.
struct IslandGroupPages<Content: View>: View {
    let focus: UUID?
    let slide: IslandGroupSlide?
    let height: CGFloat
    @ViewBuilder var content: (UUID?) -> Content

    var body: some View {
        let pages = slide.map { [$0.from, $0.to] } ?? [focus]
        let dy = slide?.entryOffset(height: height) ?? 0
        ZStack {
            ForEach(pages, id: \.self) { id in
                page(id)
                    .offset(y: id == focus ? 0 : -dy)
                    .transition(.asymmetric(insertion: .offset(y: dy), removal: .identity))
                    .allowsHitTesting(slide == nil)
                    .accessibilityHidden(id != focus)
            }
        }
        .frame(height: height, alignment: .top)
        .animation(slide == nil ? nil : IslandGroupSlide.animation, value: focus)
    }

    @ViewBuilder private func page(_ id: UUID?) -> some View {
        if #available(macOS 14, *) {
            content(id).geometryGroup()
        } else {
            content(id).compositingGroup()
        }
    }
}
