import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// Records page: single-column timeline feed. The delivered text lives on the card (long text expands inline, the ASR original text collapses),
/// and playback expands inside the current card; a lightweight playback anchor is shown only when the card scrolls out of the viewport.
struct RecordsPageView: View {
    @ObserveDebugUIHotReload private var uiHotReload
    @Environment(\.locale) private var interfaceLocale
    @EnvironmentObject private var appServices: AppServices
    private let coordinator: DictationHistoryCoordinator
    private let contentWidth: CGFloat
    private let requestedRecordID: UUID?
    @ObservedObject private var model: RecordsPageModel
    @State private var searchText = ""
    @State private var expandedTextIDs: Set<UUID> = []
    @State private var scrollTargetID: UUID?
    @State private var deleteCandidate: DictationRecord?
    @State private var statusFilter = 0
    @State private var sourceFilter = ""
    @State private var dateDays = 0
    @State private var oldestFirst = false
    @State private var page = 0
    /// Frequent users have dozens a day, so the default page is 20 items (options 5 / 10 / 20).
    @State private var pageSize = 20
    @State private var playingCardFrame: CGRect?
    @State private var hasMeasuredPlayingCard = false
    @State private var feedViewportSize = CGSize.zero

    init(
        coordinator: DictationHistoryCoordinator,
        model: RecordsPageModel,
        contentWidth: CGFloat,
        requestedRecordID: UUID? = nil
    ) {
        self.coordinator = coordinator
        self.model = model
        self.contentWidth = contentWidth
        self.requestedRecordID = requestedRecordID
    }

    var body: some View {
        Group {
            let _ = interfaceLocale
            let state = model.uiState
            let visibleRecords = filteredRecords(from: state.records)

            PageContainer(bottom: visibleRecords.isEmpty ? 0 : Theme.Layout.pageBottom) {
                VStack(alignment: .leading, spacing: Theme.Layout.mainPageSpacing) {
                    header(totalCount: state.records.count, visibleCount: visibleRecords.count)
                        .frame(width: pageWidth, alignment: .leading)

                    filters.frame(width: pageWidth)
                    feed(records: pageRecords(visibleRecords), isLoading: state.isLoading)
                        .frame(width: pageWidth)
                    if !visibleRecords.isEmpty {
                        pagination(total: visibleRecords.count).frame(width: pageWidth)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.Colors.mainBackground)
            .overlay(alignment: .bottomTrailing) {
                if let toast = state.toast, Self.failureNotice(toast.kind) == nil {
                    DictionaryToastView(
                        message: toastMessage(for: toast.kind),
                        canUndo: false,
                        undoTitle: "",
                        onUndo: {}
                    )
                    .padding(Theme.Spacing.xxl)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast.id) {
                        let toastID = toast.id
                        try? await Task.sleep(for: .seconds(4.2))
                        model.dismissToast(id: toastID)
                    }
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.playback?.recordID)
            .animation(.easeOut(duration: 0.18), value: state.toast)
            // Action failures go to the error floating window; success notices still use the in-page Toast.
            .onChange(of: state.toast) { toast in
                guard let toast, let notice = Self.failureNotice(toast.kind) else { return }
                appServices.notices.postOperationFailure(
                    icon: .asset("V2Records"), source: L10n.Notices.Records.kind,
                    title: notice.title, body: notice.body, level: notice.level)
                model.dismissToast(id: toast.id)
            }
            .overlay {
                if let record = deleteCandidate {
                    SVConfirmDialog(title: CreatorCopy.deleteRecord, message: CreatorCopy.deleteRecordHint,
                        confirm: CreatorCopy.delete, destructive: true,
                        onCancel: { deleteCandidate = nil }, onConfirm: {
                            deleteCandidate = nil
                            Task { await model.deleteRecord(id: record.id) }
                        })
                }
            }
            .onChange(of: searchText) { _ in resetPage() }
            .onChange(of: sourceFilter) { _ in resetPage() }
            .onChange(of: statusFilter) { _ in resetPage() }
            .onChange(of: dateDays) { _ in resetPage() }
            .onChange(of: oldestFirst) { _ in resetPage() }
            .onChange(of: pageSize) { _ in resetPage() }
            .task {
                await model.load()
                if let requestedRecordID {
                    if model.uiState.records.contains(where: { $0.id == requestedRecordID }) {
                        returnToPlaybackRecord(requestedRecordID)
                    } else { model.presentMissingRouteToast() }
                }
            }
            .onReceive(coordinator.objectWillChange) { _ in
                Task { await model.syncFromSnapshot() }
            }
            .onChange(of: model.playback?.recordID) { recordID in
                playingCardFrame = nil
                hasMeasuredPlayingCard = false
                guard let recordID else { return }
                Task { await model.loadWaveform(for: recordID) }
            }
            .onDisappear {
                model.stopPlayback()
            }
        }.debugUIHotReloadable()
    }

    /// Consistent with the Dictionary page, the page width expands with the main window; the title and the feed share the left and right edges.
    private var pageWidth: CGFloat {
        max(0, contentWidth - Theme.Layout.pageMarginH * 2)
    }

    // MARK: - Title row

    private func header(totalCount: Int, visibleCount: Int) -> some View {
        SVPageHeader(title: CreatorCopy.records, metadata: hasFilters ? CreatorCopy.filteredCount(visibleCount, totalCount) : CreatorCopy.recordCount(totalCount))
    }

    @ViewBuilder private var filters: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            // Design mock: the search field and the four filters are on the same row; when the window is too narrow the filters wrap to the next row.
            if pageWidth < 830 {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    searchField
                    CreatorChipsLayout(spacing: Theme.Spacing.md) { pickerItems }
                }
            } else {
                // Design mock V2Records: search takes 4 of the 12 columns, and each of the four filters takes 2.
                let span = { (columns: Int) in Theme.Layout.pageSpan(columns, contentWidth: pageWidth) }
                HStack(spacing: Theme.Layout.pageGutter) {
                    searchField.frame(width: span(4))
                    sourcePicker.frame(width: span(2))
                    SVSelect(values: statusOptions, selection: $statusFilter, height: Self.filterHeight,
                             accessibilityTitle: CreatorCopy.allStatuses, fillsWidth: true).frame(width: span(2))
                    SVSelect(values: dateOptions, selection: $dateDays, height: Self.filterHeight,
                             accessibilityTitle: CreatorCopy.anyDate, fillsWidth: true).frame(width: span(2))
                    SVSelect(values: orderOptions, selection: $oldestFirst, height: Self.filterHeight, isBare: true,
                             accessibilityTitle: CreatorCopy.newest, fillsWidth: true).frame(width: span(2))
                }
            }
            if hasFilters {
                SVLink(title: CreatorCopy.clearFilters) {
                    searchText = ""; sourceFilter = ""; statusFilter = 0; dateDays = 0; oldestFirst = false
                    resetPage()
                }
            }
        }
    }

    /// Filter bar control height (design mock 45, 40 after scaling): the search field, source, status, date, and sort share the same height.
    static let filterHeight: CGFloat = 45

    private var hasFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !sourceFilter.isEmpty || statusFilter != 0 || dateDays != 0 || oldestFirst
    }

    private var searchField: some View {
        DictionarySearchField(text: $searchText, placeholder: AppCopy.searchRecordsPlaceholder,
            clearAccessibilityLabel: L10n.AppRecords.recordsClearSearch)
    }

    private var sourceApplications: [DictationSourceContext] {
        var seen: Set<String> = []
        return model.uiState.records.compactMap(\.sourceContext).filter { seen.insert($0.sourceFilterID).inserted }
            .sorted { $0.sourceDisplayName.localizedCaseInsensitiveCompare($1.sourceDisplayName) == .orderedAscending }
    }

    private var sourcePicker: some View {
        SVMenuButton(accessibilityLabel: CreatorCopy.sourceApplication, minWidth: 220, sections: { sourceMenuSections }) {
            HStack(spacing: Theme.Spacing.sm) {
                if sourceFilter.isEmpty { Text(CreatorCopy.allApplications) }
                else if sourceFilter == "unknown" { Text(CreatorCopy.sourceUnknown) }
                else {
                    SourceApplicationLabel(source: sourceApplications.first { $0.sourceFilterID == sourceFilter }, showsScene: false)
                }
                Spacer(minLength: nightScaled(8))
                SVIcon(asset: "V2ChevronDown", size: nightScaled(14)).foregroundStyle(Theme.Colors.textMuted)
            }.font(Typography.control()).foregroundStyle(Theme.Colors.textPrimary)
                // Same frame set as `SVSelect` on the right: control background, 1px stroke, same height.
                .padding(.leading, Theme.Spacing.md).padding(.trailing, Theme.Spacing.sm)
                .frame(minWidth: 144, maxWidth: .infinity, minHeight: nightScaled(Self.filterHeight), maxHeight: nightScaled(Self.filterHeight))
                .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small).stroke(Theme.Colors.nightBorder, lineWidth: 1))
                .contentShape(Rectangle())
        }
    }

    private var sourceMenuSections: [SVMenuSection] {
        var items = [SVMenuItem(title: CreatorCopy.allApplications, isSelected: sourceFilter.isEmpty) { sourceFilter = "" }]
        items += sourceApplications.map { source in
            SVMenuItem(title: source.sourceDisplayName, icon: .view(AnyView(SourceApplicationIcon(source: source))),
                         isSelected: sourceFilter == source.sourceFilterID) { sourceFilter = source.sourceFilterID }
        }
        if model.uiState.records.contains(where: { $0.sourceContext == nil }) {
            items.append(SVMenuItem(title: CreatorCopy.sourceUnknown, isSelected: sourceFilter == "unknown") { sourceFilter = "unknown" })
        }
        return [SVMenuSection(items: items)]
    }

    @ViewBuilder private var pickerItems: some View {
            sourcePicker
            SVSelect(values: statusOptions, selection: $statusFilter, width: 160, height: Self.filterHeight,
                     accessibilityTitle: CreatorCopy.allStatuses)
            SVSelect(values: dateOptions, selection: $dateDays, width: 160, height: Self.filterHeight,
                     accessibilityTitle: CreatorCopy.anyDate)
            SVSelect(values: orderOptions, selection: $oldestFirst, width: 160, height: Self.filterHeight, isBare: true,
                     accessibilityTitle: CreatorCopy.newest)
    }

    private var statusOptions: [(Int, String)] {
        [(0, CreatorCopy.allStatuses), (1, CreatorCopy.saved), (2, CreatorCopy.failed)]
    }

    private var dateOptions: [(Int, String)] {
        [(0, CreatorCopy.anyDate)] + [7, 14, 30].map { ($0, CreatorCopy.lastDays($0)) }
    }

    private var orderOptions: [(Bool, String)] {
        [(false, CreatorCopy.newest), (true, CreatorCopy.oldest)]
    }

    private func pageRecords(_ records: [DictationRecord]) -> [DictationRecord] {
        let index = min(page, max(0, (records.count - 1) / pageSize))
        return Array(records.dropFirst(index * pageSize).prefix(pageSize))
    }

    private var paginationSlotCount: Int { pageWidth < 800 ? 5 : 7 }
    private var paginationSpacing: CGFloat { pageWidth < 640 ? 4 : 6 }

    private func pagination(total: Int) -> some View {
        let gap: CGFloat = pageWidth < 640 ? 8 : 12
        let controlsWidth = CGFloat(paginationSlotCount + 2) * 32
            + CGFloat(paginationSlotCount + 1) * paginationSpacing
        let sideWidth = max(0, (pageWidth - controlsWidth - gap * 2) / 2)
        return HStack(spacing: gap) {
            pageRange(total: total)
                .frame(width: sideWidth, alignment: .leading)
            HStack(spacing: paginationSpacing) { pageControls(total: total) }
                .frame(width: controlsWidth, height: 36)
            pageSizePicker
                .frame(width: sideWidth, alignment: .trailing)
        }
    }

    private func pageRange(total: Int) -> some View {
        let current = min(page, max(1, (total + pageSize - 1) / pageSize) - 1)
        let start = total == 0 ? 0 : current * pageSize + 1
        let end = min(total, (current + 1) * pageSize)
        let fullRange = CreatorCopy.pageRange(start, end, total)
        let compactRange = "\(start.formatted(.number.locale(interfaceLocale)))–\(end.formatted(.number.locale(interfaceLocale))) / \(total.formatted(.number.locale(interfaceLocale)))"
        return Text(pageWidth < 800 ? compactRange : fullRange)
            .font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
            .monospacedDigit().lineLimit(1).accessibilityLabel(fullRange)
    }

    private var pageSizePicker: some View {
        SVSelect(values: [5, 10, 20].map { ($0, pageWidth < 640 ? CreatorCopy.compactPerPage($0) : CreatorCopy.perPage($0)) },
                 selection: $pageSize, width: pageWidth < 640 ? 136 : 156, height: 40,
                 accessibilityTitle: CreatorCopy.records)
    }

    @ViewBuilder private func pageControls(total: Int) -> some View {
        let pagination = RecordsPagination(total: total, pageSize: pageSize, page: page)
        let slots = pagination.slots(capacity: paginationSlotCount)
        Group {
            SVIconButton(systemImage: "chevron.left", label: CreatorCopy.previous,
                       isDisabled: pagination.current == 0) { selectPage(pagination.current - 1) }
                .help(CreatorCopy.previous)
                .frame(width: 32, height: 32)
            ForEach(Array(slots.enumerated()), id: \.offset) { _, slot in
                switch slot {
                case .page(let index):
                    SVPageNumber(number: index + 1, isSelected: index == pagination.current,
                                    accessibilityLabel: CreatorCopy.pageNumber(index + 1)) { selectPage(index) }
                case .ellipsis:
                    Text("…").font(Typography.control())
                        .foregroundStyle(Theme.Colors.textMuted)
                        .frame(width: 32, height: 32)
                        .accessibilityHidden(true)
                case .empty:
                    Color.clear.frame(width: 32, height: 32).accessibilityHidden(true)
                }
            }
            SVIconButton(systemImage: "chevron.right", label: CreatorCopy.next,
                       isDisabled: pagination.current == pagination.count - 1) { selectPage(pagination.current + 1) }
                .help(CreatorCopy.next)
                .frame(width: 32, height: 32)
        }
    }

    private func selectPage(_ index: Int) {
        model.stopPlayback()
        page = max(0, index)
    }

    private func resetPage() { selectPage(0) }

    // MARK: - Feed

    private func feed(records: [DictationRecord], isLoading: Bool) -> some View {
        GeometryReader { viewport in
            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: false) {
                    if isLoading && model.uiState.records.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else if records.isEmpty {
                        // Final: the empty state is visually centered in the content area — centered over the visible area and then shifted up to offset the height of the page header and filter bar.
                        emptyState
                            .padding(.bottom, Theme.Layout.night(120))
                            .frame(maxWidth: .infinity, minHeight: max(viewport.size.height, Theme.Layout.night(260)))
                    } else {
                        LazyVStack(spacing: Theme.Spacing.md) {
                            Color.clear.frame(height: 0).id("records-page-top")
                            ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                                if index == 0 || !Calendar.current.isDate(record.createdAt, inSameDayAs: records[index - 1].createdAt) {
                                    Text(record.createdAt.formatted(Date.FormatStyle(date: .complete, time: .omitted).locale(interfaceLocale)))
                                        .font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, index == 0 ? 0 : 12)
                                }
                                feedCard(record)
                                    .id(record.id)
                                    .background {
                                        if model.playback?.recordID == record.id {
                                            GeometryReader { cardProxy in
                                                Color.clear.preference(
                                                    key: RecordsPlayingCardFramePreferenceKey.self,
                                                    value: cardProxy.frame(in: .named(Self.feedCoordinateSpace))
                                                )
                                            }
                                        }
                                    }
                            }
                        }
                        .padding(.bottom, Theme.Spacing.xxl)
                        .background(RecordsScrollAppearance())
                    }
                }
                .onChange(of: page) { _ in scrollProxy.scrollTo("records-page-top", anchor: .top) }
                .onChange(of: pageSize) { _ in scrollProxy.scrollTo("records-page-top", anchor: .top) }
                .coordinateSpace(name: Self.feedCoordinateSpace)
                .overlay(alignment: playbackAnchorPlacement == .top ? .top : .bottom) {
                    playbackAnchor(model.uiState)
                }
                .onPreferenceChange(RecordsPlayingCardFramePreferenceKey.self) { frame in
                    // nil = the measurement card was evicted by LazyVStack prefetch: clearing and writing would flip between
                    // nil ⇄ frame on re-materialization, scheduling a new transaction on every beat. Keep the last known frame;
                    // the reset when the playback target changes is handled by onChange(of: model.playback?.recordID).
                    guard let frame, playingCardFrame != frame else { return }
                    playingCardFrame = frame
                    hasMeasuredPlayingCard = true
                }
                .onAppear {
                    feedViewportSize = viewport.size
                }
                .onChange(of: viewport.size) { size in
                    feedViewportSize = size
                }
                .onChange(of: scrollTargetID) { target in
                    guard let target else { return }
                    withAnimation(.easeOut(duration: 0.22)) {
                        scrollProxy.scrollTo(target, anchor: .center)
                    }
                    Task { @MainActor in
                        await Task.yield()
                        if scrollTargetID == target {
                            scrollTargetID = nil
                        }
                    }
                }
            }
        }
    }

    private static let feedCoordinateSpace = "records-feed-scroll"

    /// Common card construction.
    private func baseCard(_ record: DictationRecord) -> RecordsFeedCard {
        RecordsFeedCard(
            record: record,
            isPlayable: model.uiState.playableRecordIDs.contains(record.id),
            isRetrying: model.uiState.retryingRecordID == record.id,
            playback: playback(for: record.id),
            waveformPeaks: playbackPeaks(recordID: record.id),
            waveformUnavailable: model.waveforms[record.id]?.isUnavailable == true,
            onLoadWaveform: { await model.loadWaveform(for: record.id) },
            isExpanded: expandedTextIDs.contains(record.id),
            onTogglePlay: {
                Task { await model.togglePlayback(for: record) }
            },
            onSeek: { time in
                await model.seekPlayback(for: record, to: time)
            },
            onClosePlayback: { model.stopPlayback() },
            onRetry: {
                Task { await model.retryRecord(record) }
            },
            onCopy: model.copyText,
            onDelete: { delete(record) },
            onToggleExpand: { toggleExpanded(record.id) },
            startsAudioExpanded: page == 0 && record.id == filteredRecords(from: model.uiState.records).first?.id,
            onDownload: { Task { await model.exportAudio(for: record) } }
        )
    }

    private func feedCard(_ record: DictationRecord) -> some View {
        baseCard(record)
    }

    /// Empty state (design mock Records · empty): device voice input icon, title, and a one-line description, centered in the content area.
    @ViewBuilder private var emptyState: some View {
        let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(spacing: Theme.Spacing.md) {
            if model.uiState.loadFailed {
                SVIcon(asset: "V2Alert", size: Theme.Layout.night(30)).foregroundStyle(Theme.Colors.error)
                Text(L10n.Notices.Records.loadFailedTitle)
                    .font(Typography.emptyTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .padding(.top, Theme.Spacing.xs)
                Text(L10n.Notices.Common.loadFailedBody)
                    .font(Typography.body())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: Theme.Layout.night(440))
                SVButton(title: L10n.Notices.Action.retry, size: .row) {
                    Task { await model.load() }
                }
                .padding(.top, Theme.Spacing.sm)
            } else if isSearching || hasFilters {
                Text(isSearching ? L10n.AppRecords.recordsNoMatchesTitle(searchText) : CreatorCopy.noFilteredRecords)
                    .font(Typography.sectionTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.center)
            } else {
                SVIcon(asset: "OnboardingHardwareDictate", size: Theme.Layout.night(30)).foregroundStyle(Theme.Colors.textMuted)
                Text(AppCopy.recordsEmptyTitle)
                    .font(Typography.emptyTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .padding(.top, Theme.Spacing.xs)
                Text(AppCopy.recordsEmptyBody)
                    .font(Typography.body())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: Theme.Layout.night(440))
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Inline playback and unfocused anchor

    @ViewBuilder
    private func playbackAnchor(_ state: RecordsPageUIState) -> some View {
        if let playback = model.playback,
           let placement = playbackAnchorPlacement,
           let record = state.records.first(where: { $0.id == playback.recordID }) {
            RecordsPlaybackAnchor(
                playback: playback,
                placement: placement,
                onTogglePlay: {
                    Task { await model.togglePlayback(for: record) }
                },
                onClose: { model.stopPlayback() },
                onReturnToRecord: {
                    returnToPlaybackRecord(playback.recordID)
                }
            )
            .padding(Theme.Spacing.md)
            .transition(.opacity)
        }
    }

    private var playbackAnchorPlacement: RecordsPlaybackAnchorVisibility.Placement? {
        RecordsPlaybackAnchorVisibility.placement(
            hasPlayback: model.playback != nil,
            hasMeasuredPlayingCard: hasMeasuredPlayingCard,
            playingCardFrame: playingCardFrame,
            viewportSize: feedViewportSize
        )
    }

    private func playback(for recordID: UUID) -> RecordPlaybackUIState? {
        guard model.playback?.recordID == recordID else { return nil }
        return model.playback
    }

    private func playbackPeaks(recordID: UUID) -> [Float] {
        guard let waveform = model.waveforms[recordID] else { return [] }
        return waveform.peaks
    }

    private func returnToPlaybackRecord(_ recordID: UUID) {
        searchText = ""
        statusFilter = 0
        dateDays = 0
        if let index = filteredRecords(from: model.uiState.records).firstIndex(where: { $0.id == recordID }) { page = index / pageSize }
        scrollTargetID = nil
        Task { @MainActor in
            await Task.yield()
            scrollTargetID = recordID
        }
    }

    // MARK: - Actions

    private func toggleExpanded(_ recordID: UUID) {
        if expandedTextIDs.contains(recordID) {
            expandedTextIDs.remove(recordID)
        } else {
            expandedTextIDs.insert(recordID)
        }
    }

    private func delete(_ record: DictationRecord) {
        deleteCandidate = record
    }

    private func filteredRecords(from records: [DictationRecord]) -> [DictationRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = Date().addingTimeInterval(-Double(dateDays) * 86400)
        return records.filter {
            (query.isEmpty || $0.rawText.localizedCaseInsensitiveContains(query) || $0.polishedText?.localizedCaseInsensitiveContains(query) == true)
                && (sourceFilter.isEmpty || ($0.sourceContext?.sourceFilterID ?? "unknown") == sourceFilter)
                && (statusFilter == 0 || (statusFilter == 1 ? $0.status == .delivered : $0.status != .delivered))
                && (dateDays == 0 || $0.createdAt >= start)
        }.sorted { oldestFirst ? $0.createdAt < $1.createdAt : $0.createdAt > $1.createdAt }
    }

    private func countText(total: Int, visible: Int) -> String {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return L10n.AppRecords.recordsSearchCount(visible, total)
        }
        return total == 1
            ? L10n.AppRecords.recordsCountOne
            : L10n.AppRecords.recordsCountMany(total)
    }

    /// Failure-type Toasts are now carried by the error floating window; ones that return nil are still in-page Toasts.
    private static func failureNotice(_ kind: RecordsToastKind)
        -> (title: String, body: String?, level: NoticeCenter.Level)? {
        switch kind {
        case .deleteFailed: (L10n.Notices.Records.deleteFailed, L10n.Notices.Common.diskBody, .error)
        case .clearFailed: (L10n.Notices.Records.clearFailed, L10n.Notices.Common.diskBody, .error)
        case .retryFailed: (L10n.Notices.Records.retryFailedTitle, L10n.Notices.Records.retryFailedBody, .error)
        case .audioUnavailable: (L10n.Notices.Records.audioUnavailable, nil, .warning)
        case .exportFailed: (L10n.Notices.Records.exportFailed, L10n.Notices.Common.diskBody, .error)
        case .routeRecordMissing: (L10n.Notices.Records.missing, nil, .info)
        case .cleared, .deleted, .retrySucceeded, .copied, .exported: nil
        }
    }

    private func toastMessage(for kind: RecordsToastKind) -> String {
        switch kind {
        case .cleared:
            L10n.AppRecords.recordsToastCleared
        case .deleted:
            L10n.AppRecords.recordsToastDeleted
        case .deleteFailed:
            L10n.AppRecords.recordsToastDeleteFailed
        case .clearFailed:
            L10n.AppRecords.recordsToastClearFailed
        case .retrySucceeded:
            L10n.AppRecords.recordsToastRetrySucceeded
        case .retryFailed:
            L10n.AppRecords.recordsToastRetryFailed
        case .copied:
            L10n.AppRecords.recordsToastCopied
        case .audioUnavailable:
            L10n.AppRecords.recordsToastAudioUnavailable
        case .exported: CreatorCopy.exported
        case .exportFailed: CreatorCopy.exportFailed
        case .routeRecordMissing:
            CreatorCopy.notRetrieved
        }
    }
}

private struct RecordsPlayingCardFramePreferenceKey: PreferenceKey {
    static let defaultValue: CGRect? = nil

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}
