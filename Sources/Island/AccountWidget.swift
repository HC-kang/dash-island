import SwiftUI

/// Square account cell: gauge + label + independent hover tips
/// (body usage · status chip · warning caption — like the status light).
struct AccountWidget: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.islandMotion) private var motion
    let model: WidgetViewModel
    var isDragging: Bool = false
    var isDropTarget: Bool = false
    /// When false, hang-below tips are owned by `GaugeClusterView` (outside ScrollView clip).
    var embedHangTips: Bool = true

    /// Hover on the cell body (usage tooltip below).
    @State private var isHovered = false
    /// Hover on the status light only (separate tip — not whole-cell).
    @State private var statusHovered = false
    /// Hover on the under-gauge warning/notice line only.
    @State private var captionHovered = false

    /// Outer cell width (gauge sits inside with padding).
    static let cellSize: CGFloat = IslandModel.cellSize
    /// Fixed cell height — room for gauge + title + caption slot without vertical reflow.
    static let cellHeight: CGFloat = IslandGeometry.accountHeight
    private static let gaugeSize: CGFloat = 80
    /// Always reserved so error captions never push the gauge/title up.
    private static let captionSlotHeight: CGFloat = 15
    /// Invisible hit pad so a 6pt dot is actually reachable.
    private static let statusHit: CGFloat = 18
    /// Gap between cell bottom and the top edge of hang-down tips.
    static let tipGap: CGFloat = AccountHoverTips.tipGap

    private var focus: WindowUsage? {
        guard !model.isAwaitingFirstSample, let s = model.usageSnapshot else { return nil }
        return s.ownWindows.filter { $0.isReported && $0.usedFraction >= 1 }
            .max { ($0.resetAt ?? .distantFuture) < ($1.resetAt ?? .distantFuture) } ?? s.primary
    }

    private var centerLabel: String? {
        guard let focus else { return nil }
        if model.vendorID == "agy" { return String(localized: "Model") }
        return Locale.ui.identifier.hasPrefix("ko") ? WorkForecast.windowName(focus.kind.shortLabel) : focus.kind.shortLabel
    }

    private var showingSecondary: Bool {
        guard let focus, let snapshot = model.usageSnapshot else { return false }
        return focus != snapshot.primary && model.secondaryFraction != nil
    }

    private var focusPercent: Int {
        if showingSecondary, let secondary = model.secondaryFraction {
            return IslandGlance.percent(secondary)
        }
        return model.centerPercent
    }

    var body: some View {
        let signals = [model.recentCallAt, model.lastIncreaseAt].compactMap { $0 }
        // Expire a badge even if the next poll is delayed. No repeating timer.
        TimelineView(.explicit([Date.distantPast] + signals.map { $0.addingTimeInterval(180) }.sorted())) { _ in
            let activity = DialActivity.signal(call: model.recentCallAt, increase: model.lastIncreaseAt, at: Date())
            cell(activity: activity)
        }
    }

    private func cell(activity: DialActivity) -> some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 2) {
                ZStack {
                    GaugeRingView(
                        primaryFraction: showingSecondary ? model.secondaryFraction ?? model.primaryFraction : model.primaryFraction,
                        projectedPrimaryFraction: showingSecondary ? nil : model.projectedPrimaryFraction,
                        secondaryFraction: showingSecondary ? model.primaryFraction : model.secondaryFraction,
                        tertiaryFraction: model.tertiaryFraction,
                        centerPercent: focusPercent,
                        burnRatio: model.burnRatio,
                        tint: model.tint,
                        size: Self.gaugeSize,
                        phaseOffset: BurnMotion.phaseOffset(for: model.id),
                        centerLabel: centerLabel, activity: activity
                    )
                    .opacity(model.isAwaitingFirstSample ? 0 : model.staleAtBuild ? 0.54 : 1)
                    .animation(reduceMotion || !motion.allowsMotion ? nil : .easeInOut(duration: 0.42), value: model.burnRatio)
                    // A new reading sweeps the rings instead of snapping.
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.6), value: model.primaryFraction)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.6), value: model.secondaryFraction)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.6), value: model.tertiaryFraction)

                    if model.isAwaitingFirstSample {
                        if model.latestFailed {
                            Image(systemName: "exclamationmark.circle")
                                .font(.system(size: 24)).foregroundStyle(IslandColor.warning)
                        } else {
                            ProgressView().controlSize(.small).colorScheme(.dark).transition(.opacity)
                        }
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: model.isAwaitingFirstSample)
                .frame(width: Self.gaugeSize, height: Self.gaugeSize)
                .offset(y: 2)

                Text(model.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DialText.account)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: Self.cellSize - 8)
                    .frame(height: 13)

                // Fixed slot: empty cells keep the same metrics as captioned ones.
                captionSlot
                    .frame(height: Self.captionSlotHeight)
                    .frame(maxWidth: Self.cellSize - 10)
            }
            // 4 + 80 + 2 + 13 + 2 + 15 + 4 = cellHeight (120).
            .padding(.top, 4)
            .padding(.bottom, 4)
            // Top-align so growing captions cannot center-shift the gauge upward.
            .frame(width: Self.cellSize, height: Self.cellHeight, alignment: .top)
            .background(cellBackground(activity))
            .overlay(alignment: .topTrailing) {
                DialActivityMark(activity: activity).padding(.trailing, 6).padding(.top, 69)
            }
            .overlay(alignment: .topLeading) {
                VendorLogoView(vendorID: model.vendorID, size: 11)
                    .padding(.top, 8)
                    .padding(.leading, 9)
                    .allowsHitTesting(false)
            }
            // Body hover = usage only. Status + caption own their hovers.
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovered = hovering
                }
            }

            // Status chip sits above the card in z-order so it wins hit-testing.
            statusChip
                .padding(.top, 4)
                .padding(.trailing, 4)
                .zIndex(20)
        }
        .frame(width: Self.cellSize, height: Self.cellHeight)
        .scaleEffect(isDragging ? 1.06 : 1)
        // Hang-below tips (usage / caption) — optional embed for non-scroll hosts.
        // Inside ScrollView they are clipped; cluster draws them outside instead.
        .overlay(alignment: .top) {
            if embedHangTips,
               isHovered, !statusHovered, !captionHovered, !model.hoverWindows.isEmpty
            {
                AccountHoverTips.usageCard(model: model)
                    .offset(y: Self.cellHeight + Self.tipGap)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if embedHangTips,
               captionHovered, !statusHovered, captionDetailBody != nil || hasCaptionTiming
            {
                AccountHoverTips.captionCard(model: model)
                    .offset(y: Self.cellHeight + Self.tipGap)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .allowsHitTesting(false)
                    .zIndex(25)
            }
        }
        // Status tip stays in-cell (near chip) — short enough not to need hoist.
        .overlay(alignment: .topTrailing) {
            if statusHovered {
                statusTooltip
                    .offset(x: -2, y: Self.statusHit + 6)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .zIndex(30)
            }
        }
        // Cluster reads this to elevate zIndex + draw hang tips outside ScrollView.
        // Only publish when active so reduce can clear when all widgets go idle
        // (see WidgetHoverElevatePreference).
        .preference(
            key: WidgetHoverElevatePreference.self,
            value: {
                let chrome = WidgetHoverChrome(
                    accountID: model.id,
                    showUsage: isHovered && !statusHovered && !captionHovered
                        && !model.hoverWindows.isEmpty,
                    showCaption: captionHovered && !statusHovered
                        && (captionDetailBody != nil || hasCaptionTiming),
                    showStatus: statusHovered
                )
                return chrome.isActive ? [chrome] : []
            }()
        )
        .contextMenu {
            managedContextMenu
        }
        .onTapGesture {
            if !isDragging { UsageDetailPanel.shared.toggle(model: model) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([accessibilitySummary, activity.label].compactMap { $0 }.joined(separator: ". "))
        .accessibilityHint("Click to open or close usage details")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { UsageDetailPanel.shared.toggle(model: model) }
        .accessibilityAction(named: "Move left") { move(model.id, by: -1) }
        .accessibilityAction(named: "Move right") { move(model.id, by: 1) }
        .accessibilityAction(named: "Rename") {
            if let a = AccountStore.shared.accounts.first(where: { $0.id == model.id }) {
                AccountChromeActions.rename(accountID: a.id, currentLabel: a.label)
            }
        }
        .accessibilityAction(named: "Sign in again") {
            if let a = AccountStore.shared.accounts.first(where: { $0.id == model.id }) {
                AccountChromeActions.reauthenticate(account: a)
            }
        }
        .accessibilityAction(named: "Remove") {
            if let a = AccountStore.shared.accounts.first(where: { $0.id == model.id }) {
                AccountChromeActions.remove(accountID: a.id, label: a.label)
            }
        }
    }

    @ViewBuilder
    private var managedContextMenu: some View {
        if let account = AccountStore.shared.accounts.first(where: { $0.id == model.id }) {
            Button("Usage details…") { UsageDetailPanel.shared.show(model: model) }
            Divider()
            Button("Rename…") {
                AccountChromeActions.rename(accountID: account.id, currentLabel: account.label)
            }
            Button("Sign in again") {
                AccountChromeActions.reauthenticate(account: account)
            }
            Divider()
            // Reorder without dragging (keyboard / VoiceOver path, ui-10).
            Button("Move Left") { move(account.id, by: -1) }
                .disabled(index(of: account.id) == 0)
            Button("Move Right") { move(account.id, by: 1) }
                .disabled(index(of: account.id) == AccountStore.shared.accounts.count - 1)
            Divider()
            Button("Remove…", role: .destructive) {
                AccountChromeActions.remove(accountID: account.id, label: account.label)
            }
        }
    }

    private func index(of id: AccountID) -> Int? {
        AccountStore.shared.accounts.firstIndex { $0.id == id }
    }

    private func move(_ id: AccountID, by delta: Int) {
        guard let from = index(of: id) else { return }
        do { try AccountStore.shared.move(id: id, toIndex: from + delta) } catch {
            Log.accounts.warn("reorder failed account=\(id.short) error=\(error.localizedDescription)")
        }
    }

    private func cellBackground(_ activity: DialActivity) -> some View {
        DialSurface(selected: isDropTarget,
                    highlighted: isHovered || isDragging, radius: 15, activity: activity)
            .shadow(color: isDragging ? Color.black.opacity(0.45) : .clear, radius: isDragging ? 12 : 0, y: 6)
    }

    private var captionDetailBody: String? {
        if let detail = model.detailCaption, !detail.isEmpty { return detail }
        if let err = model.errorCaption, !err.isEmpty { return err }
        if let notice = model.noticeCaption, !notice.isEmpty { return notice }
        return nil
    }

    private var hasCaptionTiming: Bool {
        model.lastCheckedAt != nil || model.retryAt != nil || model.lastSuccessAt != nil
    }

    /// Fixed-height caption row for the reset time, secondary usage or a warning.
    @ViewBuilder
    private var captionSlot: some View {
        if model.errorCaption != nil || model.noticeCaption != nil {
            if model.needsReauth, let account = AccountStore.shared.accounts.first(where: { $0.id == model.id }) {
                // A truncated "reauth: codex log…" told users what to type; offer the action.
                Button { AccountChromeActions.reauthenticate(account: account) } label: {
                    captionLabel(String(localized: "Sign in ›"), isError: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sign in again to \(account.label)")
            } else {
                // The age lives in the caption card: the cell fits ~14 characters.
                captionLabel(model.errorCaption ?? model.noticeCaption ?? "", isError: model.errorCaption != nil)
            }
        } else if model.staleAtBuild && !model.isAwaitingFirstSample {
            captionLabel(String(localized: "Previous reading"), isError: false)
        } else if let top = focus {
            let weekly = model.usageSnapshot?.secondary.flatMap { window -> String? in
                guard window.kind == .weekly, window.isReported, top.kind != .weekly else { return nil }
                return WorkForecast.windowName("wk") + " " + String(IslandGlance.percent(window.usedFraction)) + "%"
            }
            let scoped = model.usageSnapshot?.tertiary.flatMap { window -> String? in
                guard model.vendorID == "claude", top.kind == .weekly,
                      model.usageSnapshot?.secondary == nil, window.isReported,
                      let fraction = model.tertiaryFraction else { return nil }
                return window.displayLabel + " " + String(IslandGlance.percent(fraction)) + "%"
            }
            let reset = top.resetAt.map { "↻ " + UsagePace.clock($0, now: Date()) }
            Text(top.usedFraction >= 1 ? String(localized: "Limit reached") : (scoped ?? reset ?? weekly ?? String(localized: "used")))
                .font(.system(size: 10, weight: top.usedFraction >= 0.8 ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(top.usedFraction >= 1 ? IslandColor.critical : top.usedFraction >= 0.8 ? IslandColor.warning : DialText.detail)
                .lineLimit(1).minimumScaleFactor(0.85)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }

    private func captionLabel(_ text: String, isError: Bool) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(
                isError
                    ? IslandColor.critical.opacity(captionHovered ? 1 : 0.85)
                    : IslandColor.warning.opacity(captionHovered ? 1 : 0.9)
            )
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .truncationMode(.tail)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(captionHovered ? 0.08 : 0.03))
            )
            .frame(maxWidth: Self.cellSize - 10)
            .contentShape(Capsule())
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.1)) {
                    captionHovered = hovering
                }
            }
            .accessibilityLabel(isError ? "error \(text)" : "notice \(text)")
            .accessibilityHint("Shows full message on hover")
            .zIndex(15)
    }

    /// Traffic-light with a real hit target (not just a 6pt circle).
    private var statusChip: some View {
        ZStack {
            Circle()
                .fill(Color.clear)
                .frame(width: Self.statusHit, height: Self.statusHit)
                .contentShape(Rectangle())

            Circle()
                .fill(statusDotColor)
                .frame(width: 6, height: 6)
                .overlay(
                    Circle()
                        .strokeBorder(Color.black.opacity(0.35), lineWidth: 0.5)
                )
                .shadow(color: statusDotColor.opacity(0.55), radius: model.health == .ok ? 0 : 2)
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                statusHovered = hovering
            }
        }
        .accessibilityLabel("status \(model.healthTooltip)")
        .accessibilityAddTraits(.isStaticText)
    }

    private var statusDotColor: Color {
        if model.staleAtBuild || model.isAwaitingFirstSample { return IslandColor.warning }
        if focus?.usedFraction == 1 { return IslandColor.critical }
        switch model.health {
        case .ok:
            return IslandColor.ok // soft green
        case .warn:
            return IslandColor.warning
        case .error:
            return IslandColor.critical
        }
    }

    private var statusTooltip: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let timing = UsageOrchestrator.formatErrorTimingLines(
                lastCheckedAt: model.errorCaption != nil ? model.lastCheckedAt : nil,
                lastSuccessAt: model.errorCaption != nil ? model.lastSuccessAt : nil,
                retryAt: model.errorCaption != nil ? model.retryAt : nil,
                now: context.date
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(model.healthTooltip)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(white: 0.92))
                ForEach(Array(timing.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundStyle(Color(white: 0.72))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(AccountHoverTips.tipBackground())
            .fixedSize()
        }
    }

    private var accessibilitySummary: String {
        var parts = model.isAwaitingFirstSample ? [model.title, model.errorCaption ?? WorkForecast.Reason.waiting.label] : [String(localized: "\(model.title), \(focusPercent) percent")]
        if model.staleAtBuild && !model.isAwaitingFirstSample { parts.append(WorkForecast.Reason.stale.label) }
        if let caption = model.errorCaption, !caption.isEmpty {
            parts.append(caption)
        }
        parts.append(contentsOf: model.hoverLines)
        return parts.joined(separator: ". ")
    }
}

/// Hover chrome for cluster: elevate slot + hoist hang-below tips out of ScrollView.
/// Accumulates active chrome from all cells; empty when nothing is hovered.
enum WidgetHoverElevatePreference: PreferenceKey {
    static var defaultValue: [WidgetHoverChrome] { [] }

    static func reduce(value: inout [WidgetHoverChrome], nextValue: () -> [WidgetHoverChrome]) {
        value.append(contentsOf: nextValue())
    }
}
