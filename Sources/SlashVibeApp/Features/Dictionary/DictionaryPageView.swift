import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

struct DictionaryPageView: View {
    @ObserveDebugUIHotReload private var uiHotReload

    @Environment(\.locale) private var interfaceLocale
    @EnvironmentObject private var appServices: AppServices
    let coordinator: UserDictionaryCoordinator
    let contentWidth: CGFloat

    @StateObject private var model: DictionaryPageModel
    @StateObject private var importModel: DictionaryImportModel
    @State private var searchText = ""
    /// Visible height of the word list scroll area: the empty state is visually centered against it.
    @State private var bodyViewportHeight: CGFloat = 0
    @AppStorage(AppPreferenceKeys.Dictionary.autoLearnEnabled, store: AppPreferenceStore.current) private var autoLearnEnabled = true
    @State private var sourceFilter = DictionarySourceFilter.all
    @State private var selectedWordID: Int64?
    @State private var deleteCandidate: UserDictionaryEntry?
    @State private var editorContext: EditorContext?
    @State private var editorText = ""
    @State private var editorFailure: DictionaryEditorFailure?
    @State private var isSaving = false
    @State private var discardPresented = false
    @State private var importPresented = false
    @State private var previewContext: ImportPreviewContext?
    @State private var visibleWordAnchor: String?
    @State private var pendingScrollAnchor: String?
    @FocusState private var isEditorInputFocused: Bool

    init(
        coordinator: UserDictionaryCoordinator,
        contentWidth: CGFloat,
        importModel: DictionaryImportModel? = nil
    ) {
        self.coordinator = coordinator
        self.contentWidth = contentWidth
        _importModel = StateObject(wrappedValue: importModel ?? DictionaryImportModel(coordinator: coordinator))
        _model = StateObject(
            wrappedValue: DictionaryPageModel(coordinator: coordinator)
        )
    }

    var body: some View {
        Group {
            let _ = interfaceLocale
            let state = model.uiState
            let filteredEntries = filteredEntries(from: state.entries)

            ZStack(alignment: .bottomTrailing) {
                PageContainer {
                VStack(alignment: .leading, spacing: 0) {
                    header(entryCount: state.entries.count, visibleCount: filteredEntries.count)
                        .padding(.bottom, Theme.Layout.mainPageSpacing)

                    searchField.padding(.bottom, Theme.Spacing.lg)
                    sourceFilters.padding(.bottom, isImportPreview ? 0 : 24)
                    if isImportPreview {
                        Text(importSelectionError)
                            .font(Typography.caption())
                            .foregroundStyle(Theme.Colors.error)
                            .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
                            .accessibilityHidden(importSelectionError.isEmpty)
                    }

                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            Group {
                                if state.isLoading && state.entries.isEmpty {
                                    ProgressView()
                                        .frame(maxWidth: .infinity, minHeight: 260)
                                } else if sourceFilter == .recognized && filteredEntries.isEmpty {
                                    learnedEmptyState
                                } else if filteredEntries.isEmpty && !isImportPreview {
                                    // Final: the empty state is visually centered in the content area — centered over the visible area and then shifted up to offset the height of the page header and filter bar.
                                    emptyState(searchQuery: searchText)
                                        .padding(.bottom, Theme.Layout.night(120))
                                        .frame(minHeight: max(bodyViewportHeight, Theme.Layout.night(260)))
                                } else {
                                    VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                                        wordGrid(entries: filteredEntries)
                                        Text(CreatorCopy.dictionarySourceHint)
                                            .font(Typography.caption())
                                            .foregroundStyle(Theme.Colors.textMuted)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .coordinateSpace(name: "dictionaryBody")
                        .background(GeometryReader { geometry in
                            Color.clear
                                .onAppear { bodyViewportHeight = geometry.size.height }
                                .onChange(of: geometry.size.height) { bodyViewportHeight = $0 }
                        })
                        .onPreferenceChange(DictionaryWordFrames.self) { frames in
                            if let target = pendingScrollAnchor, frames[target] != nil {
                                pendingScrollAnchor = nil
                                Task { @MainActor in
                                    await Task.yield()
                                    proxy.scrollTo(target, anchor: .top)
                                }
                            }
                            if let first = DictionaryImportScrollPolicy.firstVisibleExistingAnchor(in: frames) {
                                visibleWordAnchor = first
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                }

                if let editorContext {
                    Group {
                        if editorFailure == .duplicateWord {
                            duplicateWordOverlay
                        } else {
                            editorOverlay(context: editorContext)
                        }
                    }
                    .transition(.opacity)
                }

                if importPresented {
                    DictionaryImportOverlayView(model: importModel, contentWidth: contentWidth,
                        onDismiss: { importPresented = false })
                        .transition(.opacity)
                }

                if let toast = state.toast, toast.kind != .saveFailed {
                    DictionaryToastView(
                        message: toastMessage(for: toast.kind),
                        canUndo: toast.canUndo,
                        undoTitle: L10n.AppDictionary.dictionaryToastUndo,
                        onUndo: {
                            Task { await model.undoToast(kind: toast.kind) }
                        }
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
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.Colors.mainBackground)
            .animation(.easeOut(duration: 0.18), value: state.toast)
            // Save failures go to the error floating window; success notices still use the in-page Toast.
            .onChange(of: state.toast) { toast in
                guard let toast, toast.kind == .saveFailed else { return }
                appServices.notices.postOperationFailure(
                    icon: .asset("V2Dictionary"), source: L10n.Notices.Dictionary.kind,
                    title: L10n.Notices.Dictionary.saveFailedTitle, body: L10n.Notices.Common.diskBody)
                model.dismissToast(id: toast.id)
            }
            .animation(.easeOut(duration: 0.18), value: editorContext?.id)
            .task { await model.load() }
            .onAppear {
                importModel.onFinish = { result in
                    importPresented = false
                    finishImportPreview()
                    model.refreshEntries()
                    model.presentImportedToast(count: result.importedCount)
                }
                importModel.onFailure = { model.presentSaveFailedToast() }
            }
            .onChange(of: importModel.step) { step in
                if step == .review && !importModel.selectableCandidates.isEmpty {
                    beginImportPreview()
                } else if step == .done {
                    importModel.finish()
                }
            }
            .onExitCommand {
                if isImportPreview && importModel.canDismiss { cancelImportPreview() }
            }
            .onChange(of: model.uiState.entries.map(\.id)) { ids in
                if let selectedWordID, !ids.contains(selectedWordID) { self.selectedWordID = nil }
            }
            .overlay {
                if let entry = deleteCandidate {
                    SVConfirmDialog(title: CreatorCopy.deleteWord, message: CreatorCopy.deleteWordHint + "\n" + entry.word,
                        confirm: CreatorCopy.delete, destructive: true,
                        onCancel: { deleteCandidate = nil }, onConfirm: {
                            deleteCandidate = nil
                            Task { await model.deleteWord(id: entry.id) }
                        })
                }
                if discardPresented {
                    SVConfirmDialog(title: CreatorCopy.unsavedChanges, message: CreatorCopy.unsavedHint,
                        confirm: CreatorCopy.discard, destructive: true,
                        onCancel: { discardPresented = false }, onConfirm: { discardPresented = false; closeEditor() })
                }
            }
        }.debugUIHotReloadable()
    }

    // MARK: - Header

    private func header(entryCount: Int, visibleCount: Int) -> some View {
        HStack(alignment: .bottom, spacing: Theme.Spacing.xxl) {
            SVPageHeader(title: CreatorCopy.dictionary,
                metadata: isImportPreview
                    ? L10n.AppDictionary.dictionaryImportPreviewCount(entryCount, importModel.selectableCandidates.count)
                    : countText(total: entryCount, visible: visibleCount, searchQuery: searchText))

            Spacer(minLength: 0)

            if isImportPreview {
                SVPageButton(title: CreatorCopy.cancel, systemImage: "xmark",
                    disabled: !importModel.canDismiss) { cancelImportPreview() }
                SVPageButton(title: L10n.AppDictionary.dictionaryImportConfirmAction(importModel.selectedCount),
                    systemImage: "checkmark", primary: true, disabled: !importModel.canImport) { importModel.startImport() }
            } else {
                DictionaryImportButton(title: L10n.AppDictionary.dictionaryImportEntryButton) {
                    importModel.clearFile()
                    importPresented = true
                }
                DictionaryNewWordButton(
                    title: AppCopy.addWord,
                    isDisabled: model.uiState.entries.count >= UserDictionaryLimit.maxWords
                ) { openEditor(.add) }
            }
        }
    }

    private var searchField: some View {
        DictionarySearchField(
            text: $searchText,
            placeholder: AppCopy.searchWordsOrPhrases,
            clearAccessibilityLabel: L10n.AppDictionary.dictionaryClearSearch
        )
    }

    // UI-only: the user explicitly classified all existing legacy terms as manually added.
    // No provenance fields or storage are changed; automatic collection is not connected.
    private enum DictionarySourceFilter: CaseIterable {
        case all, recognized, custom

        /// An entry takes the matching filter item by its own source; the icon and hint copy are maintained in this enum only.
        init(source: UserDictionaryEntry.Origin) {
            switch source {
            case .learned: self = .recognized
            case .manual: self = .custom
            }
        }

        var title: String {
            switch self {
            case .all: CreatorCopy.allTerms
            case .recognized: CreatorCopy.recognized
            case .custom: CreatorCopy.manual
            }
        }

        /// Design mock: All has no count (the total is already in the page header); the other two items show source and count.
        func label(count: Int) -> String {
            switch self {
            case .all: AppCopy.allTab
            case .recognized: AppCopy.autoAddedCount(count)
            case .custom: AppCopy.addedByYouCount(count)
            }
        }

        var icon: String? {
            switch self {
            case .recognized: "NightRecognizedSource"
            case .custom: "NightManualSource"
            case .all: nil
            }
        }
    }

    /// Design mock V2Dictionary: outer card background plus a thin border, with inner padding and item spacing both 4.
    private var sourceFilters: some View {
        HStack(spacing: Theme.Layout.night(4)) {
            ForEach(DictionarySourceFilter.allCases, id: \.self) { filter in
                Button { sourceFilter = filter } label: {
                    HStack(spacing: Theme.Spacing.sm) {
                        if let icon = filter.icon {
                            SVIcon(asset: icon, size: Theme.Layout.night(20))
                        }
                        Text(filter.label(count: count(for: filter)))
                    }
                    .font(Typography.body(.medium))
                    .foregroundStyle(sourceFilter == filter ? Theme.Colors.accentGreen : Theme.Colors.textMuted)
                    .padding(.horizontal, Theme.Spacing.md).frame(height: Theme.Layout.night(32))
                }
                .buttonStyle(SVSelectionButtonStyle(isSelected: sourceFilter == filter)).focusable(false)
                .accessibilityAddTraits(sourceFilter == filter ? [.isSelected] : [])
            }
        }
        .padding(Theme.Layout.night(4))
        .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).stroke(Theme.Colors.cardBorder, lineWidth: 1))
    }

    private func count(for filter: DictionarySourceFilter) -> Int {
        let entries = model.uiState.entries
        switch filter {
        case .all: return entries.count
        case .recognized: return entries.filter { $0.source == .learned }.count
        case .custom: return entries.filter { $0.source == .manual }.count
        }
    }

    /// "Auto-add" has no words yet: explain where words come from; when the feature is off, say where to turn it on.
    private var learnedEmptyState: some View {
        VStack(spacing: Theme.Spacing.md) {
            if let icon = sourceFilter.icon { SVIcon(asset: icon, size: 24).foregroundStyle(Theme.Colors.textMuted) }
            Text(AppCopy.dictionaryLearnedEmptyTitle).font(Typography.sectionTitle())
            Text(autoLearnEnabled ? AppCopy.dictionaryLearnedEmptyHint : AppCopy.dictionaryLearnedEmptyOff)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.textMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
    }

    // MARK: - List

    private func wordGrid(entries: [UserDictionaryEntry]) -> some View {
        CreatorChipsLayout(spacing: Theme.Spacing.md) {
            ForEach(entries) { entry in
                let origin = DictionarySourceFilter(source: entry.source)
                Button { openEditor(.edit(entry)) } label: {
                    HStack(spacing: Theme.Spacing.sm) {
                        if let icon = origin.icon {
                            SVIcon(asset: icon, size: Theme.Layout.night(20))
                                .foregroundStyle(Theme.Colors.textMuted)
                        }
                        Text(entry.word).font(Typography.body(.medium))
                            .foregroundStyle(Theme.Colors.textPrimary)
                    }
                    .padding(.horizontal, Theme.Spacing.lg).frame(height: Theme.Layout.night(40))
                }
                .buttonStyle(SVSelectionButtonStyle(isSelected: !isImportPreview && selectedWordID == entry.id, outlined: true))
                .focusable(false)
                .help(origin.title)
                .accessibilityAddTraits(!isImportPreview && selectedWordID == entry.id ? [.isSelected] : [])
                .id("word-\(entry.id)")
                .background(wordFrame(anchor: "word-\(entry.id)"))
                .disabled(isImportPreview)
                .svContextMenu(label: entry.word) {
                    [SVMenuSection(items: [
                        SVMenuItem(title: L10n.AppDictionary.dictionaryEditAccessibility(entry.word), icon: .asset("V2Edit")) {
                            openEditor(.edit(entry))
                        },
                        SVMenuItem(title: CreatorCopy.delete, icon: .asset("V2Trash"), isDestructive: true) {
                            deleteCandidate = entry
                        },
                    ])]
                }
            }
            if isImportPreview {
                ForEach(visibleImportCandidates) { candidate in
                    DictionaryImportCandidateChip(word: candidate.word,
                        isSelected: importModel.selectedCandidateIDs.contains(candidate.id),
                        isDisabled: !importModel.canDismiss) {
                            importModel.toggleCandidate(id: candidate.id)
                        }
                        .id("import-\(candidate.id)")
                        .background(wordFrame(anchor: "import-\(candidate.id)"))
                }
            }
        }
    }

    private var isImportPreview: Bool { previewContext != nil }

    private var visibleImportCandidates: [UserDictionaryImport.Candidate] {
        guard sourceFilter != .recognized else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return importModel.selectableCandidates.filter { query.isEmpty || $0.word.localizedCaseInsensitiveContains(query) }
    }

    private var importSelectionError: String {
        switch importModel.selectionFailure {
        case .overCapacity(let remaining): L10n.AppDictionary.dictionaryImportSelectionOverCapacity(remaining)
        case .duplicatesChanged: L10n.AppDictionary.dictionaryImportSelectionDuplicatesChanged
        case nil: ""
        }
    }

    private func beginImportPreview() {
        guard previewContext == nil, let first = importModel.selectableCandidates.first else { return }
        previewContext = ImportPreviewContext(search: searchText, filter: sourceFilter, anchor: visibleWordAnchor)
        searchText = ""
        sourceFilter = .all
        pendingScrollAnchor = "import-\(first.id)"
        importPresented = false
    }

    private func cancelImportPreview() {
        guard importModel.canDismiss else { return }
        finishImportPreview()
        importModel.clearFile()
    }

    private func finishImportPreview() {
        guard let context = previewContext else { return }
        searchText = context.search
        sourceFilter = context.filter
        pendingScrollAnchor = context.anchor
        previewContext = nil
    }

    private func wordFrame(anchor: String) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: DictionaryWordFrames.self,
                value: [anchor: geometry.frame(in: .named("dictionaryBody"))])
        }
    }

    private struct ImportPreviewContext {
        let search: String
        let filter: DictionarySourceFilter
        let anchor: String?
    }

    /// Empty state (design mock Dictionary · empty): icon, title, and one-line description centered in the content area, with no bottom frame or button (the page header already has add and import).
    private func emptyState(searchQuery: String) -> some View {
        let hasQuery = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: Theme.Spacing.md) {
            if model.uiState.loadFailed {
                SVIcon(asset: "V2Alert", size: Theme.Layout.night(22)).foregroundStyle(Theme.Colors.error)
                Text(L10n.Notices.Dictionary.loadFailedTitle)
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
            } else if hasQuery {
                Text(L10n.AppDictionary.dictionaryNoMatchesTitle(searchText))
                    .font(Typography.sectionTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                SVLink(title: L10n.AppDictionary.dictionaryNoMatchesAction) { searchText = "" }
            } else {
                SVIcon(asset: "V2Dictionary", size: Theme.Layout.night(22)).foregroundStyle(Theme.Colors.textMuted)
                Text(AppCopy.dictionaryEmptyTitle)
                    .font(Typography.emptyTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .padding(.top, Theme.Spacing.xs)
                Text(AppCopy.dictionaryEmptyBody)
                    .font(Typography.body())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: Theme.Layout.night(440))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func emptyStateButton(
        title: String,
        filled: Bool,
        icon: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.sm) {
                if let icon {
                    Image(systemName: icon)
                        .font(Typography.symbol(.micro, .semibold))
                }
                Text(title)
                    .font(Typography.caption())
                    .fontWeight(.semibold)
            }
            .foregroundStyle(filled ? Theme.Colors.inkPrimary : Theme.Colors.ink2)
            .padding(.horizontal, Theme.Spacing.sm)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
            .background(
                filled ? Theme.Colors.controlTint : Color.clear,
                in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
            )
            .overlay {
                if !filled {
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .strokeBorder(Theme.Colors.inkPrimary.opacity(0.14), lineWidth: 1)
                }
            }
        }
        .buttonStyle(.svSurface(6))
        .focusable(false)
    }

    // MARK: - Editor

    private func editorOverlay(context: EditorContext) -> some View {
        SVDialog(title: context.isEditing ? L10n.AppDictionary.dictionaryEditorEditTitle : L10n.AppDictionary.dictionaryEditorAddTitle,
            width: .points(560), height: context.isEditing ? 268 : 280,
            onClose: isSaving ? nil : { requestCloseEditor() }) {
            editorFields(context: context)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        } footer: {
            editorActions(context: context)
        }.onAppear { isEditorInputFocused = true }
    }

    private func editorFields(context: EditorContext) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(CreatorCopy.wordOrPhrase)
                .font(context.isEditing ? Typography.caption() : Typography.body())
                .foregroundStyle(Theme.Colors.textMuted).frame(height: 18)
                .padding(.top, context.isEditing ? 8 : 0)
            TextField(L10n.AppDictionary.dictionaryEditorPlaceholder, text: $editorText)
                .textFieldStyle(.plain).font(Typography.body())
                .disabled(isSaving)
                .focused($isEditorInputFocused).onSubmit { saveEditorWord() }
                .onChange(of: editorText) { newValue in
                    editorFailure = UserDictionaryWord.normalize(newValue).count > UserDictionaryLimit.maxCharactersPerWord
                        ? .wordTooLong(limit: UserDictionaryLimit.maxCharactersPerWord)
                        : nil
                }
                .padding(.horizontal, Theme.Spacing.lg).frame(height: 40)
                .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                .padding(.top, Theme.Spacing.sm)
            if context.isEditing {
                Text(CreatorCopy.wordHint).font(Typography.body())
                    .foregroundStyle(Theme.Colors.textMuted).frame(height: 18)
                    .padding(.top, Theme.Spacing.sm)
            }
            Text(editorErrorText).font(Typography.caption())
                .foregroundStyle(Theme.Colors.error)
                .frame(maxWidth: .infinity, minHeight: context.isEditing ? 20 : 36,
                    maxHeight: context.isEditing ? 20 : 36, alignment: context.isEditing ? .leading : .topLeading)
                .accessibilityHidden(editorFailure == nil)
                .padding(.top, context.isEditing ? 4 : 8)
        }
    }

    private func editorActions(context: EditorContext) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            if let entry = context.entry {
                SVPageButton(title: CreatorCopy.delete, destructive: true, disabled: isSaving) {
                    closeEditor()
                    deleteCandidate = entry
                }
            }
            if context.isEditing {
                Spacer()
            } else {
                Text(CreatorCopy.wordHint)
                    .font(Typography.body())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            SVPageButton(title: CreatorCopy.cancel, fillsWidth: !context.isEditing, disabled: isSaving) { requestCloseEditor() }
                .frame(width: context.isEditing ? nil : 80)
            SVPageButton(title: !context.isEditing && isSaving ? L10n.AppDictionary.dictionaryEditorSaving
                : (context.isEditing ? L10n.AppDictionary.dictionaryEditorSaveAction : L10n.AppDictionary.dictionaryEditorAddAction),
                primary: true, fillsWidth: !context.isEditing, disabled: isSaveDisabled) { saveEditorWord() }
                .frame(width: context.isEditing ? nil : 112)
        }
    }

    private var duplicateWordOverlay: some View {
        SVDialog(title: L10n.AppDictionary.dictionaryEditorDuplicateTitle,
            width: .points(560), height: 178, onClose: { closeEditor() }) {
            Text(L10n.AppDictionary.dictionaryEditorDuplicateHint)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            HStack {
                Spacer()
                SVPageButton(title: L10n.AppDictionary.dictionaryImportDoneAction,
                    primary: true) { closeEditor() }
            }
        }
    }

    private func requestCloseEditor() {
        guard !isSaving else { return }
        if DictionaryEditorClosePolicy.requiresConfirmation(
            text: editorText, originalText: editorContext?.entry?.word ?? "",
            failure: editorFailure
        ) { discardPresented = true }
        else { closeEditor() }
    }

    private var editorErrorText: String {
        guard let editorFailure else { return "" }
        switch editorFailure {
        case .emptyWord:
            return L10n.AppDictionary.dictionaryErrorEmpty
        case .wordTooLong(let limit):
            return L10n.AppDictionary.dictionaryErrorTooLong(limit)
        case .duplicateWord:
            return L10n.AppDictionary.dictionaryErrorDuplicate
        case .wordLimitReached(let limit):
            return L10n.AppDictionary.dictionaryErrorLimit(limit)
        case .persistence:
            return L10n.AppDictionary.dictionaryErrorPersistence
        }
    }

    private var isSaveDisabled: Bool {
        isSaving || UserDictionaryWord.normalize(editorText).isEmpty
            || UserDictionaryWord.normalize(editorText).count > UserDictionaryLimit.maxCharactersPerWord
    }

    private func openEditor(_ context: EditorContext) {
        selectedWordID = context.entry?.id
        editorContext = context
        editorText = context.entry?.word ?? ""
        editorFailure = nil
        isSaving = false
    }

    private func closeEditor() {
        editorContext = nil
        editorText = ""
        editorFailure = nil
        isSaving = false
    }

    private func saveEditorWord() {
        guard let editorContext, !isSaveDisabled else { return }
        isSaving = true
        let rawWord = editorText
        Task {
            let failure: DictionaryEditorFailure?
            switch editorContext {
            case .add:
                failure = await model.addWord(rawWord: rawWord)
            case .edit(let entry):
                failure = await model.updateWord(id: entry.id, rawWord: rawWord)
            }

            isSaving = false
            if let failure {
                editorFailure = failure
            } else {
                closeEditor()
            }
        }
    }

    // MARK: - Projection helpers

    private func filteredEntries(from entries: [UserDictionaryEntry]) -> [UserDictionaryEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            let matchesSource = switch sourceFilter {
            case .all: true
            case .recognized: entry.source == .learned
            case .custom: entry.source == .manual
            }
            return matchesSource && (query.isEmpty || entry.word.localizedCaseInsensitiveContains(query))
        }
    }

    private func columnCount() -> Int {
        let availableContentWidth = max(0, contentWidth - Theme.Layout.mainContentPadding * 2)
        if availableContentWidth < 520 { return 1 }
        if availableContentWidth < 780 { return 2 }
        return 3
    }

    private func countText(total: Int, visible: Int, searchQuery: String) -> String {
        let hasQuery = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasQuery {
            return L10n.AppDictionary.dictionarySearchCount(visible, total)
        }
        if total == 1 {
            return L10n.AppDictionary.dictionaryWordCountOne
        }
        return L10n.AppDictionary.dictionaryWordCountMany(total)
    }

    private func toastMessage(for kind: DictionaryToastKind) -> String {
        switch kind {
        case .added(let word):
            return L10n.AppDictionary.dictionaryToastAdded(word)
        case .updated(let word):
            return L10n.AppDictionary.dictionaryToastUpdated(word)
        case .deleted(let word):
            return L10n.AppDictionary.dictionaryToastDeleted(word)
        case .restored(let word):
            return L10n.AppDictionary.dictionaryToastRestored(word)
        case .imported(let count):
            return count == 1
                ? L10n.AppDictionary.dictionaryToastImportedOne
                : L10n.AppDictionary.dictionaryToastImportedMany(count)
        case .duplicateSkipped:
            return CreatorCopy.duplicateSkipped
        case .saveFailed:
            return L10n.AppDictionary.dictionaryToastSaveFailed
        }
    }

}

// MARK: - Editor context

private enum EditorContext: Equatable {
    case add
    case edit(UserDictionaryEntry)

    var id: String {
        switch self {
        case .add:
            return "add"
        case .edit(let entry):
            return "edit-\(entry.id)"
        }
    }

    var isEditing: Bool {
        if case .edit = self { return true }
        return false
    }

    var entry: UserDictionaryEntry? {
        if case .edit(let entry) = self { return entry }
        return nil
    }
}
