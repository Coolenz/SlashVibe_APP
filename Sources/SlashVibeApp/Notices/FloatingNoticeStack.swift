import AppKit
import SlashVibeApplication
import SwiftUI

/// Error floating window: snaps to the main area's 12-column grid -- right edge aligned to the content area's right edge, top aligned to its top edge, 4 columns wide,
/// card spacing = column gap (design spec ErrFloatComponent "Spec"). At most 3 cards are shown; the rest fold into one row.
struct FloatingNoticeStack: View {
    @ObservedObject var center: NoticeCenter
    /// Main area width (excluding the sidebar).
    let mainWidth: CGFloat
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let entries = center.snapshot.entries
        let shown = expanded ? entries : Array(entries.prefix(NoticeQueue<NoticeCenter.Content>.maxVisible))
        VStack(alignment: .trailing, spacing: Theme.Layout.pageGutter) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                FloatingNoticeCard(entry: entry, onClose: { center.dismiss(entry.id) })
                    .transition(cardTransition(index: index))
            }
            if !expanded, center.snapshot.collapsedCount > 0 {
                moreRow(center.snapshot.collapsedCount)
                    .transition(.opacity)
            }
        }
        .frame(width: cardWidth)
        .padding(.top, Theme.Layout.pageTop)
        .padding(.trailing, Theme.Layout.pageMarginH)
        .animation(.easeOut(duration: 0.18), value: entries.map(\.id))
        .onChange(of: entries.count) { count in
            if count <= NoticeQueue<NoticeCenter.Content>.maxVisible { expanded = false }
        }
    }

    /// New errors slide in from the right; the folded cards expanded by "Show all" extend downward from the "N more" row.
    private func cardTransition(index: Int) -> AnyTransition {
        index < NoticeQueue<NoticeCenter.Content>.maxVisible
            ? .move(edge: .trailing).combined(with: .opacity)
            : OverlayMotion.disclosureReveal(reduceMotion: reduceMotion)
    }

    private var cardWidth: CGFloat {
        Theme.Layout.pageSpan(4, contentWidth: max(0, mainWidth - 2 * Theme.Layout.pageMarginH))
    }

    private func moreRow(_ count: Int) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text(L10n.Notices.moreCount(count))
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
            Spacer(minLength: 0)
            Button(L10n.Notices.showAll, action: showAll)
                .buttonStyle(.plain).focusable(false)
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textPrimary)
                .underline()
        }
        .padding(.horizontal, Theme.Spacing.lg)
        .frame(height: nightScaled(36))
        // The whole "N more" row is clickable, not only the "Show all" on the right.
        .disclosureTriggerArea(action: showAll)
        .floatingSurface(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    private func showAll() {
        withAnimation(OverlayMotion.disclosure(expanding: true, reduceMotion: reduceMotion)) { expanded = true }
    }
}

/// A single floating card: source → conclusion → cause → action → technical details; the bottom light strip shortens with remaining time, and resets and pauses on hover.
struct FloatingNoticeCard: View {
    let entry: NoticeQueue<NoticeCenter.Content>.Entry
    let onClose: () -> Void

    @State private var remaining: CGFloat = 1
    @State private var expiry: Task<Void, Never>?
    @State private var copiedActionID: UUID?

    private var lead: NoticeCenter.Content { entry.notices[0].content }
    private var isMerged: Bool { entry.notices.count > 1 }
    private var duration: TimeInterval { lead.level.duration(developer: lead.isDeveloperDetail) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            header
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
                levelIcon
                Text(title)
                    .font(Typography.body(.medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let body = bodyText {
                Text(body)
                    .font(Typography.body())
                    .foregroundStyle(Theme.Colors.inkSecondaryStrong)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, indent)
            }
            if !actions.isEmpty {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(actions) { action in
                        SVButton(title: copiedActionID == action.id ? L10n.Notices.copied : action.title, size: .row,
                                 variant: action.isPrimary ? .primary : .secondary,
                                 height: nightScaled(28)) {
                            action.perform()
                            if action.isCopy { flashCopied(action.id) }
                        }
                    }
                }
                .padding(.leading, indent)
            }
            if !isMerged, let detail = lead.technicalDetail {
                technicalDetail(detail)
            }
        }
        .padding(Theme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomLeading) { lifeBand }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .floatingSurface(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .onAppear {
            startCountdown()
        }
        .onDisappear { expiry?.cancel() }
        .onHover { hovering in
            if hovering { pauseCountdown() } else { startCountdown() }
        }
        .accessibilityElement(children: .contain)
    }

    private var indent: CGFloat { nightScaled(16) + Theme.Spacing.sm }

    private var header: some View {
        HStack(spacing: Theme.Spacing.sm) {
            icon
            Text(isMerged ? lead.sourceKind : lead.sourceName)
                .font(Typography.caption(.medium))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
            Text(isMerged || lead.sourceKind == lead.sourceName
                 ? relativeTime(lead.postedAt) : "\(lead.sourceKind) · \(relativeTime(lead.postedAt))")
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(Typography.symbol(.caption, .medium))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .frame(width: nightScaled(20), height: nightScaled(20))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
            .accessibilityLabel(L10n.Notices.dismiss)
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch lead.icon {
        case .plugin(let status):
            PluginIconTile(status: isMerged ? nil : status, side: nightScaled(20))
        case .asset(let name):
            SVIcon(asset: name, size: nightScaled(12))
                .foregroundStyle(Theme.Colors.inkSecondaryStrong)
                .frame(width: nightScaled(20), height: nightScaled(20))
                .background(Theme.Colors.nightControl,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        }
    }

    private var levelIcon: some View {
        Image(systemName: levelSymbol)
            .font(Typography.symbol(.body, .semibold))
            .foregroundStyle(levelColor)
            .frame(width: nightScaled(16))
    }

    private var levelSymbol: String {
        switch lead.level {
        case .error: "exclamationmark.circle"
        case .warning: "exclamationmark.triangle"
        case .recovered: "checkmark"
        case .info: "info.circle"
        }
    }

    private var levelColor: Color {
        switch lead.level {
        case .error: Theme.Colors.error
        case .warning: Theme.Colors.warning
        case .recovered: Theme.Colors.logoAccent
        case .info: Theme.Colors.textMuted
        }
    }

    private var title: String {
        guard isMerged, let summary = lead.groupSummary else { return lead.title }
        return summary.title(entry.notices.count)
    }

    private var bodyText: String? {
        guard isMerged else { return lead.body }
        let list = entry.notices.map(\.content.sourceName).formatted(.list(type: .and).locale(AppLocale.resolutionLocale))
        return Self.spacingCJKAndLatin(list)
    }

    /// Chinese list formatting glues the Chinese conjunction directly onto English names (e.g. "Desk Widget (lab)" + conjunction + "To-do"); add a space at the Chinese/English boundary.
    static func spacingCJKAndLatin(_ text: String) -> String {
        func isCJK(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
        }
        func isLatin(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == ")" || c == "(") }
        var out = ""
        var previous: Character?
        for c in text {
            if let p = previous, (isCJK(p) && isLatin(c)) || (isLatin(p) && isCJK(c)) { out.append(" ") }
            out.append(c)
            previous = c
        }
        return out
    }

    private func flashCopied(_ id: UUID) {
        copiedActionID = id
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            if copiedActionID == id { copiedActionID = nil }
        }
    }

    private var actions: [NoticeCenter.Action] {
        let source = isMerged ? (lead.groupSummary?.actions ?? []) : lead.actions
        // The primary button goes rightmost (design spec for dialogs).
        return source.filter { !$0.isPrimary } + source.filter(\.isPrimary)
    }

    private func technicalDetail(_ detail: String) -> some View {
        TechnicalDetailDisclosure(detail: detail, initiallyExpanded: lead.isDeveloperDetail)
            .padding(.leading, indent)
    }

    private var lifeBand: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(levelColor)
                .frame(width: proxy.size.width * remaining, height: 2)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func startCountdown() {
        expiry?.cancel()
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { remaining = 1 }
        let seconds = duration
        withAnimation(.linear(duration: seconds)) { remaining = 0 }
        expiry = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            onClose()
        }
    }

    private func pauseCountdown() {
        expiry?.cancel()
        expiry = nil
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { remaining = 1 }
    }

    private func relativeTime(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60
            ? L10n.Notices.justNow
            : date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(AppLocale.resolutionLocale))
    }
}
