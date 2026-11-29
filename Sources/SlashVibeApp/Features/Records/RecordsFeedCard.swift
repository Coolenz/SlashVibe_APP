import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// Record card in the single-column feed: the delivered text is the protagonist, with a meta row + play button + hover actions;
/// long text, inline playback, and the resident ASR original text entry all expand inside the card.
struct RecordsFeedCard: View {
    @Environment(\.locale) private var interfaceLocale
    let record: DictationRecord
    let isPlayable: Bool
    let isRetrying: Bool
    let playback: RecordPlaybackUIState?
    let waveformPeaks: [Float]
    var waveformUnavailable = false
    var onLoadWaveform: () async -> Void = {}
    let isExpanded: Bool
    let onTogglePlay: () -> Void
    let onSeek: @MainActor (TimeInterval) async -> Void
    let onClosePlayback: () -> Void
    let onRetry: () -> Void
    let onCopy: (String) -> Void
    let onDelete: () -> Void
    let onToggleExpand: () -> Void
    var startsAudioExpanded = false
    var onDownload: () -> Void = {}

    @State private var isHovered = false
    @State private var isAudioExpanded = false
    @State private var collapsedTextHeight: CGFloat = 0
    @State private var fullTextHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            metaRow
            HStack(alignment: .bottom, spacing: Theme.Spacing.xl) {
                textBlock
                Button(action: toggleAudio) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(CreatorCopy.audio)
                        SVIcon(asset: "NightChevron", size: 12).rotationEffect(.degrees(isAudioExpanded ? 180 : 0))
                    }.font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
                }.buttonStyle(.svText).focusable(false).fixedSize()
                    // The click area is at least 32pt high (extends up and down when the text height is not enough, without changing layout).
                    .disclosureTriggerArea(fillsWidth: false, action: toggleAudio)
            }
            if (record.status == .failedPendingRetry || record.status == .recognitionInterrupted) && isPlayable {
                retryRow
            }
            if record.status == .emptyRecording {
                Text(L10n.AppRecords.recordsEmptyRecordingHint).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
            }
            if isAudioExpanded {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    if isPlayable {
                        RecordsDetailDivider().padding(.vertical, Theme.Spacing.xs)
                        HStack(spacing: Theme.Spacing.md) {
                            playControl
                            RecordsInlinePlayback(
                                playback: playback ?? RecordPlaybackUIState(recordID: record.id, isPlaying: false, currentTime: 0, duration: record.duration),
                                peaks: waveformPeaks, waveformUnavailable: waveformUnavailable,
                                canStop: playback != nil, onSeek: onSeek, onClose: onClosePlayback
                            )
                            Button(action: onDownload) { SVIcon(asset: "NightDownload", size: 16).frame(width: 28, height: 28).contentShape(Rectangle()) }
                                .buttonStyle(.svIcon).focusable(false).accessibilityLabel(CreatorCopy.download).help(CreatorCopy.download)
                        }.frame(minHeight: 32)

                    } else {
                        Text(CreatorCopy.noAudio).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
                    }
                }
                .transition(OverlayMotion.disclosureReveal(reduceMotion: reduceMotion))
            }
        }
        .padding(Theme.Spacing.lg).frame(maxWidth: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.card).fill(cardFill)
                .contentShape(Rectangle())
                .onTapGesture(perform: toggleAudio)
        }
        .svContextMenu(label: L10n.AppRecords.recordsDeleteMenu) {
            [SVMenuSection(items: [SVMenuItem(title: L10n.AppRecords.recordsDeleteMenu, icon: .asset("V2Trash"),
                                                  isDestructive: true, action: onDelete)])]
        }
        .onHover { isHovered = $0 }
        .onAppear { isAudioExpanded = startsAudioExpanded }
        .task(id: isAudioExpanded) {
            if isAudioExpanded && isPlayable { await onLoadWaveform() }
        }
        .onChange(of: record.id) { _ in isAudioExpanded = startsAudioExpanded; resetTextMeasurements() }
        .onChange(of: record.recordsDisplayText) { _ in resetTextMeasurements() }
    }

    private func toggleAudio() {
        withAnimation(OverlayMotion.disclosure(expanding: !isAudioExpanded, reduceMotion: reduceMotion)) {
            isAudioExpanded.toggle()
        }
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            measuredDisplayText

            if RecordsFeedTextExpansion.showsControl(
                isExpanded: isExpanded,
                fullHeight: fullTextHeight,
                collapsedHeight: collapsedTextHeight
            ) {
                Button(action: onToggleExpand) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: "chevron.right")
                            .font(Typography.symbol(.micro, .semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        Text(isExpanded ? L10n.AppRecords.recordsCardCollapse : L10n.AppRecords.recordsCardExpand)
                    }
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.svText)
                .focusable(false)
                .padding(.top, Theme.Spacing.xs)
            }
        }
        .onPreferenceChange(RecordsFeedCollapsedTextHeightPreferenceKey.self) { height in
            updateCollapsedTextHeight(height)
        }
        .onPreferenceChange(RecordsFeedFullTextHeightPreferenceKey.self) { height in
            updateFullTextHeight(height)
        }
    }

    @ViewBuilder
    private var measuredDisplayText: some View {
        if isExpanded {
            visibleDisplayText(lineLimit: nil)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: RecordsFeedFullTextHeightPreferenceKey.self,
                            value: proxy.size.height
                        )
                    }
                }
                .background {
                    displayTextLayout(lineLimit: RecordsFeedTextExpansion.collapsedLineLimit)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: RecordsFeedCollapsedTextHeightPreferenceKey.self,
                                    value: proxy.size.height
                                )
                            }
                        }
                        .hidden()
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
        } else {
            visibleDisplayText(lineLimit: RecordsFeedTextExpansion.collapsedLineLimit)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: RecordsFeedCollapsedTextHeightPreferenceKey.self,
                            value: proxy.size.height
                        )
                    }
                }
                .background {
                    displayTextLayout(lineLimit: nil)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: RecordsFeedFullTextHeightPreferenceKey.self,
                                    value: proxy.size.height
                                )
                            }
                        }
                        .hidden()
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
        }
    }

    private func visibleDisplayText(lineLimit: Int?) -> some View {
        displayTextLayout(lineLimit: lineLimit)
            .foregroundStyle(
                record.status == .delivered
                    ? Theme.Colors.textPrimary
                    : Theme.Colors.textMuted
            )
            .textSelection(.enabled)
    }

    private func displayTextLayout(lineLimit: Int?) -> some View {
        Text(record.recordsDisplayText)
            .font(Typography.body())
            .fontWeight(.regular)
            .lineSpacing(3)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func updateCollapsedTextHeight(_ height: CGFloat) {
        guard height > 0, abs(collapsedTextHeight - height) > 0.5 else { return }
        collapsedTextHeight = height
    }

    private func updateFullTextHeight(_ height: CGFloat) {
        guard height > 0, abs(fullTextHeight - height) > 0.5 else { return }
        fullTextHeight = height
    }

    private func resetTextMeasurements() {
        collapsedTextHeight = 0
        fullTextHeight = 0
    }

    private var metaRow: some View {
        HStack(spacing: Theme.Spacing.md) {
            // Not labeled in the normal state: only records that were not delivered show a status.
            if record.status != .delivered { RecordsRecordStatusBadge(record: record) }
            SourceApplicationLabel(source: record.sourceContext)
            Spacer(minLength: 12)
            Text(RecordsTimeFormatting.string(from: record.createdAt)).monospacedDigit()
            if record.status == .delivered {
                Button { onCopy(record.polishedText ?? record.rawText) } label: { SVIcon(asset: "OnboardingCopy", size: 16).frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.svIcon).accessibilityLabel(L10n.Common.actionCopy).help(L10n.Common.actionCopy)
            }
            SVIconButton(systemImage: "trash", label: L10n.AppRecords.recordsDeleteAccessibility,
                action: onDelete
            )

        }.font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
    }

    @ViewBuilder
    private var playControl: some View {
        if isPlayable {
            Button(action: onTogglePlay) {
                Group {
                    if playback?.isPlaying == true { Image(systemName: "pause.fill").font(Typography.symbol(.caption)) }
                    else { SVIcon(asset: "NightPlay", size: 12) }
                }.frame(width: 28, height: 28).contentShape(Rectangle())
            }.buttonStyle(.svIcon).focusable(false)
                .accessibilityLabel(playback?.isPlaying == true ? L10n.AppRecords.recordsPauseAccessibility : L10n.AppRecords.recordsPlayAccessibility)
                .help(playback?.isPlaying == true ? L10n.AppRecords.recordsPauseAccessibility : L10n.AppRecords.recordsPlayAccessibility)
        }
    }

    private var metaSeparator: some View {
        Text("·")
            .foregroundStyle(Theme.Colors.textMuted.opacity(0.55))
    }

    private var retryRow: some View {
        HStack(spacing: Theme.Spacing.md) {
            if isRetrying {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.Colors.logoAccent)
            }
            SVButton(
                title: isRetrying
                    ? L10n.AppRecords.recordsRetryRunning
                    : L10n.AppRecords.recordsRetryAction,
                size: .row,
                disabled: isRetrying,
                action: onRetry
            )
        }
    }

    private var cardFill: Color {
        if isHovered { return Theme.Colors.controlTintHover }
        return Theme.Colors.cardFill
    }

    private var borderColor: Color {
        .clear
    }
}

private struct RecordsFeedCollapsedTextHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct RecordsFeedFullTextHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
