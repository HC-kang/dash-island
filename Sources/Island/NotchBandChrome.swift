import AppKit
import SwiftUI

extension IslandGlance {
    func color(normal: Color = IslandColor.liveTeal) -> Color {
        switch level {
        case .normal: return normal
        case .warning: return Color(red: 1.0, green: 0.72, blue: 0.20)
        case .critical: return Color(red: 1.0, green: 0.32, blue: 0.30)
        }
    }
}

/// Controls that live in the expanded ears beside the physical notch —
/// not a codex-style bottom footer.
struct NotchBandChrome: View {
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    /// Worst account (or total) and reset, shown in the free space beside the notch.
    var glance: IslandGlance? = nil
    var slide: IslandGroupSlide? = nil
    var previousGlance: IslandGlance? = nil
    var previousWidth: CGFloat? = nil
    var onOpenPrefs: () -> Void

    #if ISLAND_PREVIEW
    var previewRisk: ActiveQuotaRisk?
    #endif

    @ObservedObject private var work = OrcaGuardCenter.shared
    @ObservedObject private var dashboard = DashboardStore.shared
    @ObservedObject private var orchestrator = UsageOrchestrator.shared
    @State private var syncHot = false
    @State private var statusOpen = false

    private var folder: DashboardBook.Folder? {
        dashboard.book.folders.first { $0.id == dashboard.focus }
    }

    private var dashboardButton: some View {
        let name = folder?.name ?? String(localized: "All groups")
        return Button { UsageOverviewWindow.open() } label: {
            Image(systemName: "square.grid.2x2")
                .overlay(alignment: .topTrailing) {
                    if let folder {
                        Circle().fill(dashboard.book.accent(folder.id))
                            .frame(width: 5, height: 5).offset(x: 3, y: -2)
                    }
                }
        }
        .buttonStyle(BandButtonStyle())
        .accessibilityLabel("Dashboard")
        .accessibilityValue(Text(name))
        .help("Open dashboard. Scroll up or down on the island to switch groups. Right-click for all groups.")
        .contextMenu {
            if !dashboard.book.folders.isEmpty {
                groupChoice(nil)
                ForEach(dashboard.book.folders) { group in groupChoice(group) }
            }
        }
    }

    private func groupChoice(_ group: DashboardBook.Folder?) -> some View {
        let id = group?.id
        let name = group?.name ?? String(localized: "All groups")
        return Button { dashboard.focus = id } label: {
            if dashboard.focus == id { Label(name, systemImage: "checkmark") }
            else { Text(name) }
        }
    }

    private func bandText(_ text: String) -> some View {
        Text(text)
            .font(Typography.glance)
            .foregroundStyle(.white.opacity(Typography.glanceOpacity))
            .lineLimit(1)
    }

    var body: some View {
        // Equal wings keep the center clear even when one side has a longer label.
        HStack(spacing: 0) {
            leadingControls.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: notchWidth)
            trailingControls.frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        }.frame(height: notchHeight)
    }

    private static let leadingInset: CGFloat = 10

    private var leadingControls: some View {
        // A growing wing must not reveal a longer version of the outgoing text.
        let oldWidth = previousWidth.map {
            max(0, ($0 - notchWidth) / 2 - Self.leadingInset - 2 * BandButtonStyle.width)
        }
        return HStack(spacing: 0) {
            Button(action: onOpenPrefs) {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(BandButtonStyle())
            .accessibilityLabel("Preferences")
            .help("Preferences")
            .padding(.leading, Self.leadingInset)

            dashboardButton

            IslandGroupPages(focus: dashboard.focus, slide: slide, height: 18) { id in
                leadingSummary(id, info: id == dashboard.focus ? glance : previousGlance)
                    .frame(width: id == dashboard.focus ? nil : oldWidth, alignment: .leading)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(glance?.accessibility ?? "")
        }
    }

    private func leadingSummary(_ id: UUID?, info: IslandGlance?) -> some View {
        let name = dashboard.book.folders.first(where: { $0.id == id }).map { folder in
            Text(folder.name).font(.system(size: 10, weight: .medium))
                .foregroundStyle(dashboard.book.accent(folder.id))
                .lineLimit(1).frame(maxWidth: 45).fixedSize(horizontal: true, vertical: false)
                .help(folder.name)
        }
        let dot = info.flatMap { $0.leading == nil ? nil : $0.color() }.map { color in
            Circle().fill(color).frame(width: Typography.glanceDot, height: Typography.glanceDot)
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                name
                dot
                if let leading = info?.leading { bandText(leading).fixedSize() }
            }
            .padding(.leading, 4)
            HStack(spacing: 5) { name; dot }
            dot
        }
    }

    private var urgent: ActiveQuotaRisk? {
        #if ISLAND_PREVIEW
        if let previewRisk { return previewRisk }
        #endif
        return ActiveQuotaRisk.firstVisible(work.risks, group: dashboard.focus, book: dashboard.book, now: Date())
    }

    private var trailingControls: some View {
        HStack(spacing: 0) {
            if let risk = urgent {
                Button {
                    let current = work.currentRisk(risk.id)
                    guard ActiveQuotaRisk.firstVisible([risk], group: dashboard.focus,
                        book: dashboard.book, now: Date()) != nil else { return }
                    let target = current?.backup?.id == risk.backup?.id ? current?.destination(at: Date()) : nil
                    UsageOverviewWindow.open(risk.route(target))
                } label: {
                    let detail = risk.out.map { String(localized: "Risk at \(UsagePace.clock($0, now: Date()))") }
                        ?? String(localized: "Limit reached")
                    let mark = Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) {
                            VendorLogoView(vendorID: risk.vendor, size: 12)
                            Text(UsageOverview.name(risk.vendor))
                            Text(detail)
                        }.fixedSize().padding(.horizontal, 4)
                        HStack(spacing: 4) { mark; Text(detail) }.fixedSize().padding(.horizontal, 3)
                        mark.frame(width: 22)
                    }.font(.system(size: 10, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(IslandColor.warning).frame(height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).help(OrcaBrief.risk(risk, now: Date()).tooltip)
                    .accessibilityLabel(OrcaBrief.risk(risk, now: Date()).tooltip)
            } else {
                if work.risks.isEmpty, let summary = work.summary {
                    Button { UsageOverviewWindow.open(.orca) } label: {
                        Image(systemName: summary.tone == "warning" ? "exclamationmark.triangle.fill" : "checklist")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(summary.tone == "warning" ? IslandColor.warning : Color.white.opacity(0.74))
                            .frame(width: 23, height: 22).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(summary.tooltip).accessibilityLabel(summary.tooltip)
                }
                if glance?.trailing != nil || previousGlance?.trailing != nil {
                    IslandGroupPages(focus: dashboard.focus, slide: slide, height: 18) { id in
                        if let trailing = (id == dashboard.focus ? glance : previousGlance)?.trailing {
                            ViewThatFits(in: .horizontal) {
                                bandText(trailing).padding(.trailing, 2)
                                Color.clear.frame(width: 0)
                            }
                        }
                    }
                    .clipped().layoutPriority(-1)
                }
            }

            // Trailing ear — last poll age; click opens per-source status.
            Button {
                statusOpen.toggle()
                if statusOpen {
                    NotificationCenter.default.post(name: .dashIslandRequestKey, object: nil)
                }
            } label: {
                // Minute steps: a per-second label changed width and shook the glance.
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    let age = statusLabel(relativeTo: context.date)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 5, height: 5)
                            .shadow(color: statusColor.opacity(0.5), radius: isLoading ? 0 : 2)
                        ViewThatFits(in: .horizontal) {
                            Text(age).font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(syncHot || statusOpen ? 0.88 : 0.52))
                            Color.clear.frame(width: 0, height: 12)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .semibold))
                            .foregroundStyle(.white.opacity(statusOpen ? 0.55 : 0.38))
                            .rotationEffect(.degrees(statusOpen ? 180 : 0))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Per-account fetch status")
                    .accessibilityValue(Text(age))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(syncHot || statusOpen ? 0.10 : 0))
                    )
                }
            }
            .buttonStyle(.plain)
            // set(), not push/pop: a missed exit (window passthrough flips) must not
            // leave the cursor stack unbalanced.
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    syncHot = true
                    NSCursor.pointingHand.set()
                case .ended:
                    syncHot = false
                    NSCursor.arrow.set()
                }
            }
            .help("Per-account fetch status")
            .popover(isPresented: $statusOpen, arrowEdge: .bottom) {
                FetchStatusPopover(
                    statuses: orchestrator.fetchStatuses,
                    loading: isLoading,
                    budgetCaption: orchestrator.budgetCaption,
                    onRefreshAll: {
                        orchestrator.refresh()
                    }
                )
            }
            .onChange(of: statusOpen) { open in
                NotificationCenter.default.post(
                    name: .dashIslandStatusPanelOpenChanged,
                    object: open
                )
            }
            .padding(.trailing, 8)
        }
        .onDisappear {
            if syncHot {
                syncHot = false
                NSCursor.arrow.set()
            }
            if statusOpen {
                statusOpen = false
                NotificationCenter.default.post(
                    name: .dashIslandStatusPanelOpenChanged,
                    object: false
                )
            }
        }
    }

    private var effectiveUpdated: Date? {
        if DemoWidgets.isForced && AccountStore.shared.accounts.isEmpty {
            return Date().addingTimeInterval(-46)
        }
        return orchestrator.lastUpdated
    }

    private var isLoading: Bool {
        !(DemoWidgets.isForced && AccountStore.shared.accounts.isEmpty) && orchestrator.loading
    }

    private var statusColor: Color {
        if isLoading { return Color.white.opacity(0.35) }
        if orchestrator.fetchStatuses.contains(where: {
            if case .failure = $0.outcome { return true }
            return false
        }) {
            return IslandColor.critical.opacity(0.9)
        }
        if effectiveUpdated != nil { return IslandColor.liveTeal.opacity(0.9) }
        return Color.white.opacity(0.25)
    }

    private func statusLabel(relativeTo now: Date) -> String {
        if isLoading { return String(localized: "Polling…") }
        if let updated = effectiveUpdated {
            return UsageOrchestrator.formatAgeAgo(since: updated, now: now)
        }
        return "—"
    }
}

private struct BandButtonStyle: ButtonStyle {
    static let width: CGFloat = 26
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(hovering || configuration.isPressed ? 1 : 0.68))
            .frame(width: Self.width, height: 22)
            .background(.white.opacity(configuration.isPressed ? 0.17 : hovering ? 0.10 : 0),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

// MARK: - Status popover

private struct FetchStatusPopover: View {
    let statuses: [AccountFetchStatus]
    let loading: Bool
    var budgetCaption: String = ""
    var onRefreshAll: () -> Void

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = .ui
        f.unitsStyle = .abbreviated
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Sources")
                    .font(Typography.settingsTitle)
                    .foregroundStyle(.white)
                Spacer()
                if loading {
                    ProgressView()
                        .controlSize(.mini)
                        .colorScheme(.dark)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 4)

            if !budgetCaption.isEmpty {
                Text(budgetCaption)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.40))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            } else {
                Spacer().frame(height: 4)
            }

            LinearGradient(
                colors: [.clear, .white.opacity(0.06), .white.opacity(0.06), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 1)
            .padding(.horizontal, 10)

            if statuses.isEmpty {
                Text("No accounts yet")
                    .font(Typography.settingsRow)
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(14)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(statuses) { row in
                            statusRow(row, now: context.date)
                            if row.id != statuses.last?.id {
                                Rectangle()
                                    .fill(Color.white.opacity(0.05))
                                    .frame(height: 1)
                                    .padding(.horizontal, 12)
                            }
                        }
                    }
                }
            }

            LinearGradient(
                colors: [.clear, .white.opacity(0.06), .white.opacity(0.06), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 1)
            .padding(.horizontal, 10)
            .padding(.top, 4)

            Button(action: onRefreshAll) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                    Text(loading ? "Polling…" : "Refresh all")
                        .font(Typography.settingsRow)
                }
                .foregroundStyle(.white.opacity(loading ? 0.4 : 0.85))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
        .frame(width: 280)
        // Popover material only: an opaque black inside it left a seam at the arrow.
        .preferredColorScheme(.dark)
    }

    private func statusRow(_ row: AccountFetchStatus, now: Date) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VendorLogoBadge(vendorID: row.vendorID)
                .scaleEffect(0.9)

            VStack(alignment: .leading, spacing: 3) {
                Text(row.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    outcomeDot(row.outcome)
                    Text(outcomeLabel(row.outcome))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(outcomeColor(row.outcome))
                }

                if let attempt = row.lastAttemptAt {
                    Text("requested \(Self.relativeFormatter.localizedString(for: attempt, relativeTo: now))")
                        .font(.system(size: 9, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.42))
                } else {
                    Text("not requested yet")
                        .font(.system(size: 9, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.35))
                }

                if case .failure = row.outcome, let ok = row.lastSuccessAt {
                    Text("last ok \(Self.relativeFormatter.localizedString(for: ok, relativeTo: now))")
                        .font(.system(size: 9, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.35))
                }

                if let cool = row.cooldownUntil, cool > now {
                    Text("cooldown \(Self.relativeFormatter.localizedString(for: cool, relativeTo: now))")
                        .font(.system(size: 9, weight: .regular, design: .monospaced))
                        .foregroundStyle(IslandColor.warning.opacity(0.85))
                } else if let next = row.nextDueAt {
                    let label = next <= now
                        ? String(localized: "due now")
                        : String(localized: "next \(Self.relativeFormatter.localizedString(for: next, relativeTo: now))")
                    Text(label)
                        .font(.system(size: 9, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func outcomeDot(_ outcome: AccountFetchStatus.Outcome) -> some View {
        Circle()
            .fill(outcomeColor(outcome))
            .frame(width: 6, height: 6)
    }

    private func outcomeLabel(_ outcome: AccountFetchStatus.Outcome) -> String {
        switch outcome {
        case .never: return String(localized: "pending")
        case .success: return String(localized: "ok")
        case .failure(let msg): return msg
        }
    }

    private func outcomeColor(_ outcome: AccountFetchStatus.Outcome) -> Color {
        switch outcome {
        case .never: return Color.white.opacity(0.35)
        case .success: return IslandColor.liveTeal.opacity(0.95)
        case .failure: return IslandColor.critical.opacity(0.95)
        }
    }
}

extension Notification.Name {
    static let dashIslandStatusPanelOpenChanged = Notification.Name("dashIslandStatusPanelOpenChanged")
}
