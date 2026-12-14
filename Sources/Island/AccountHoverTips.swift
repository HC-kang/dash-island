import SwiftUI

/// Which hang-below / chip tips are active for one account widget.
struct WidgetHoverChrome: Equatable, Sendable {
    var accountID: AccountID
    var showUsage: Bool
    var showCaption: Bool
    var showStatus: Bool

    var isActive: Bool { showUsage || showCaption || showStatus }
}

/// Hover tips that hang **below** the cell — must not live inside a clipping ScrollView.
enum AccountHoverTips {
    static let tipGap: CGFloat = CGFloat(IslandClusterLayout.defaultTipGap)
    static let captionTipWidth: CGFloat = 268

    static func formatHoverRow(_ row: HoverWindowLine, now: Date) -> String {
        if let resetAt = row.resetAt,
           let reset = UsageOrchestrator.formatResetRemaining(until: resetAt, now: now)
        {
            return "\(row.label)  \(row.usage)  ·  \(reset)"
        }
        return "\(row.label)  \(row.usage)"
    }

    @ViewBuilder
    static func usageCard(model: WidgetViewModel) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.hoverWindows.enumerated()), id: \.offset) { _, row in
                    Text(formatHoverRow(row, now: context.date))
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundStyle(Color(white: 0.90))
                }
                ForEach([model.paceLine(now: context.date)].compactMap { $0 }, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color(white: 0.78))
                        .padding(.top, 2)
                }
                ResetCountLine(model: model)
                if let freshness = UsageOrchestrator.formatFreshnessLine(
                    lastSuccessAt: model.lastSuccessAt,
                    projectedFraction: model.projectedPrimaryFraction,
                    now: context.date
                ) {
                    Text(freshness)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .padding(.top, 2)
                }
                if let at = model.recentCallAt, (0..<180).contains(context.date.timeIntervalSince(at)) {
                    Label("Recent call at \(UsagePace.clock(at, now: context.date))", systemImage: "waveform")
                        .font(.system(size: 10, weight: .medium))
                        .modifier(ActivityInk())
                } else if DialActivity.signal(call: nil, increase: model.lastIncreaseAt, at: context.date) == .increase {
                    Label("Recent usage increase", systemImage: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 10, weight: .medium))
                        .modifier(ActivityInk())
                }
                Text("Click for details")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .padding(.top, 4)
            }
            .frame(maxWidth: 302, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(tipBackground(corner: 8))
            .overlay(alignment: .top) { tipCaret() }
        }
        .fixedSize()
    }

    @ViewBuilder
    static func captionCard(model: WidgetViewModel) -> some View {
        let isError = model.errorCaption != nil
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let body = model.detailCaption
                ?? model.errorCaption
                ?? model.noticeCaption
                ?? ""
            let timing = UsageOrchestrator.formatErrorTimingLines(
                lastCheckedAt: model.lastCheckedAt,
                lastSuccessAt: model.lastSuccessAt,
                retryAt: model.retryAt,
                now: context.date
            )
            VStack(alignment: .leading, spacing: 6) {
                if !body.isEmpty {
                    Text(body)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(
                            isError
                                ? IslandColor.critical
                                : IslandColor.warning
                        )
                        .multilineTextAlignment(.leading)
                        .lineSpacing(2)
                }
                if !timing.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(timing.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10, weight: .regular, design: .monospaced))
                                .foregroundStyle(Color(white: 0.72))
                        }
                    }
                }
            }
            .frame(width: captionTipWidth, alignment: .leading)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(tipBackground(corner: 8))
            .overlay(alignment: .top) { tipCaret() }
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    /// Shared by every tip (usage, caption, status) so they read as one family.
    static func tipBackground(corner: CGFloat = 8) -> some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(Color(red: 0.08, green: 0.08, blue: 0.09))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }

    /// The fill reaches 1 pt below the card's top edge to hide the border under
    /// the caret; the two slanted edges carry the same hairline as the card.
    private static func tipCaret() -> some View {
        ZStack(alignment: .top) {
            TipTriangle()
                .fill(Color(red: 0.08, green: 0.08, blue: 0.09))
                .frame(width: 10, height: 6)
            TipCaretEdges()
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                .frame(width: 10, height: 5)
        }
        .offset(y: -5)
    }
}

/// The two slanted edges of the caret (no base), for its hairline.
struct TipCaretEdges: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return p
    }
}

/// Upward caret for hang-below tooltips.
struct TipTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Reset credits in the hover card. Codex arrives with every poll; Claude is
/// read when the card opens (at most every 10 minutes per account).
private struct ResetCountLine: View {
    let model: WidgetViewModel
    @ObservedObject private var resets = LimitResetCenter.shared

    private var count: Int? {
        if case .ready(let offer)? = resets.offers[model.id], offer.ineligibleReason == nil {
            return offer.available
        }
        return model.usageSnapshot?.resetCreditsAvailable
    }

    var body: some View {
        // A zero-size anchor: an empty Group never appears, so it would never load.
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(width: 0, height: 0)
            if let count {
                Text("Resets  \(count) available")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color(white: 0.90))
            }
        }
        .onAppear {
            guard model.vendorID != "codex",
                  let account = AccountStore.shared.accounts.first(where: { $0.id == model.id })
            else { return }
            resets.load(account, maxAge: 10 * 60)
        }
    }
}
