import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import SwiftUI
import UniformTypeIdentifiers

struct DictionaryImportOverlayView: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var model: DictionaryImportModel
    let contentWidth: CGFloat
    var onDismiss: () -> Void

    @State private var isFileImporterPresented = false
    @State private var isDropTargeted = false

    init(model: DictionaryImportModel, contentWidth: CGFloat, onDismiss: @escaping () -> Void) {
        self.model = model
        self.contentWidth = contentWidth
        self.onDismiss = onDismiss
    }

    init(
        coordinator: UserDictionaryCoordinator,
        contentWidth: CGFloat,
        onFinish: @escaping (DictionaryImportModel.Result) -> Void,
        onFailure: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        let model = DictionaryImportModel(coordinator: coordinator)
        model.onFinish = onFinish
        model.onFailure = onFailure
        self.init(model: model, contentWidth: contentWidth, onDismiss: onDismiss)
    }

    var body: some View {
        let _ = interfaceLocale
        card
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: UserDictionaryImportFileReader.supportedContentTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileSelection(result)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .onExitCommand { dismissIfPossible() }
    }

    // MARK: - Card

    @ViewBuilder
    private var card: some View {
        if model.step == .importing {
            SVDialog(title: dialogTitle, width: .points(560), height: dialogHeight,
                onClose: model.canDismiss ? { dismissIfPossible() } : nil) {
                importingStep
            }
        } else {
            SVDialog(title: dialogTitle, width: .points(560), height: dialogHeight,
                onClose: model.canDismiss ? { dismissIfPossible() } : nil) {
                stepContent
            } footer: {
                stepActions
            }
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch model.step {
        case .select: selectStep
        case .format: formatStep
        case .review: reviewStep
        case .importing: importingStep
        case .done: doneStep
        }
    }

    @ViewBuilder
    private var stepActions: some View {
        switch model.step {
        case .select: selectActions
        case .format: formatActions
        case .review: reviewActions
        case .importing: EmptyView()
        case .done: doneActions
        }
    }

    private var dialogHeight: CGFloat {
        switch model.step {
        case .select: 360
        case .format: 420
        case .review: 308
        case .importing: 132
        case .done: 232
        }
    }

    private var dialogTitle: String {
        switch model.step {
        case .select: L10n.AppDictionary.dictionaryImportTitle
        case .format: L10n.AppDictionary.dictionaryImportFormatTitle
        case .review: L10n.AppDictionary.dictionaryImportReviewTitle
        case .importing: L10n.AppDictionary.dictionaryImportImporting
        case .done: doneTitle(importedCount: model.result?.importedCount ?? 0)
        }
    }

    // MARK: - Select

    private var selectStep: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(L10n.AppDictionary.dictionaryImportSubtitle)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            dropZone
        }
    }

    private var selectActions: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text(L10n.AppDictionary.dictionaryImportLimitsNote(UserDictionaryLimit.maxCharactersPerWord))
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Theme.Spacing.sm) {
                SVPageButton(title: L10n.AppDictionary.dictionaryImportFormatLink, fillsWidth: true) { model.showFormat() }
                    .frame(width: 136)
                SVPageButton(title: CreatorCopy.cancel, fillsWidth: true) { dismissIfPossible() }
                    .frame(width: 80)
            }
            .fixedSize()
        }
    }

    private var dropZone: some View {
        VStack(spacing: Theme.Spacing.xs) {
            SVIcon(asset: "NightDictionaryImport", size: 24)
                .foregroundStyle(Theme.Colors.inkMuted)

            Text(model.plan?.fileName ?? L10n.AppDictionary.dictionaryImportDropTitle)
                .font(Typography.sectionTitle(.regular))
                .foregroundStyle(Theme.Colors.inkPrimary)
                .multilineTextAlignment(.center)

            Text(L10n.AppDictionary.dictionaryImportOr)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.inkMuted)

            Button {
                isFileImporterPresented = true
            } label: {
                Text(L10n.AppDictionary.dictionaryImportChooseFile)
                    .font(Typography.caption())
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.Colors.inkPrimary)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .frame(width: 128)
                    .frame(minHeight: 32)
                    .background(
                        Theme.Colors.controlTint,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    )
            }
            .buttonStyle(.svSurface(6))
            .focusable(false)

            Text(model.fileFailure.map { fileFailureText($0) } ?? "")
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.error)
                .multilineTextAlignment(.center)
                .frame(height: 36)
                .accessibilityHidden(model.fileFailure == nil)
        }
        .padding(.horizontal, Theme.Spacing.lg)
        .padding(.vertical, Theme.Spacing.sm)
        .frame(maxWidth: .infinity).frame(height: 180)
        .contentShape(Rectangle())
        .onTapGesture { isFileImporterPresented = true }
        .background(
            isDropTargeted ? Theme.Colors.surfaceTint : Color.clear,
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(
                    isDropTargeted
                        ? Theme.Colors.logoAccent.opacity(0.68)
                        : Theme.Colors.inkPrimary.opacity(0.18),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
        )
    }

    // MARK: - Format

    private var formatStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.AppDictionary.dictionaryImportFormatIntro)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.inkMuted)

            VStack(spacing: 0) {
                ForEach(Self.sampleFormatLines, id: \.self) { line in
                    Text(line)
                        .font(Typography.body())
                        .foregroundStyle(Theme.Colors.inkPrimary)
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                        .padding(.horizontal, Theme.Spacing.md)
                }
            }
            .background(Theme.Colors.mainBackground)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .strokeBorder(Theme.Colors.inkPrimary.opacity(0.08), lineWidth: 1)
            }
            .padding(.top, Theme.Spacing.lg)

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(L10n.AppDictionary.dictionaryImportFormatNoteEmptyLines)
                Text(L10n.AppDictionary.dictionaryImportFormatNoteDuplicates)
            }
            .font(Typography.caption())
            .foregroundStyle(Theme.Colors.inkMuted)
            .padding(.top, Theme.Spacing.sm)
        }
    }

    private var formatActions: some View {
        HStack {
            Spacer()
            DictionaryModalButton(
                title: L10n.AppDictionary.dictionaryImportBack,
                style: .secondary
            ) { model.showSelect() }
        }
    }

    private static let sampleFormatLines = ["pull request", "refactor", "Figma tokens", "hotfix"]

    // MARK: - Review

    @ViewBuilder
    private var reviewStep: some View {
        if let plan = model.plan {
            VStack(alignment: .leading, spacing: 0) {
                fileChip(fileName: plan.fileName, lineCount: plan.candidates.count)

                ScrollView(.horizontal, showsIndicators: false) {
                    summaryChips(plan: plan)
                }
                .frame(height: 20).padding(.top, Theme.Spacing.xs)

                previewList(plan: plan)
                    .padding(.top, Theme.Spacing.sm)
                    .help(L10n.AppDictionary.dictionaryImportReviewNote(UserDictionaryLimit.maxCharactersPerWord))
            }
        }
    }

    private var reviewActions: some View {
        let addedCount = model.plan?.addedCount ?? 0
        return HStack(spacing: Theme.Spacing.sm) {
            Spacer()
            DictionaryModalButton(
                title: L10n.AppDictionary.dictionaryEditorCancel,
                style: .secondary
            ) { dismissIfPossible() }
            DictionaryModalButton(
                title: addedCount > 0
                    ? L10n.AppDictionary.dictionaryImportImportAction(addedCount)
                    : L10n.AppDictionary.dictionaryImportImportActionNoNew,
                style: .primary,
                isDisabled: addedCount == 0
            ) { model.startImport() }
        }
    }

    private func fileChip(fileName: String, lineCount: Int) -> some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "doc")
                .font(Typography.symbol(.control, .medium))
                .foregroundStyle(Theme.Colors.ink2)
                .frame(width: 20, height: 20)

            Text(fileName)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.inkPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(fileName)

            Text(L10n.AppDictionary.dictionaryImportLinesCount(lineCount))
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.inkMuted)
                .fixedSize()

            Button {
                model.clearFile()
            } label: {
                Image(systemName: "xmark")
                    .font(Typography.symbol(.micro, .semibold))
                    .foregroundStyle(Theme.Colors.inkMuted)
                    .frame(width: 20, height: 20)
                    .background(
                        Color.clear,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    )
            }
            .buttonStyle(.svIcon)
            .focusable(false)
        }
        .frame(height: 20)
    }

    private func summaryChips(plan: UserDictionaryImport.Plan) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            if plan.addedCount > 0 {
                chip(
                    L10n.AppDictionary.dictionaryImportBadgeNew(plan.addedCount),
                    text: Theme.Colors.logoAccent,
                    fill: Theme.Colors.logoAccent.opacity(0.10)
                )
            }
            if plan.duplicateCount > 0 {
                chip(
                    L10n.AppDictionary.dictionaryImportBadgeDuplicates(plan.duplicateCount),
                    text: Theme.Colors.inkMuted,
                    fill: Theme.Colors.controlTint
                )
            }
            if plan.tooLongCount > 0 {
                chip(
                    L10n.AppDictionary.dictionaryImportBadgeTooLong(plan.tooLongCount),
                    text: Theme.Colors.error,
                    fill: Theme.Colors.error.opacity(0.12)
                )
            }
            if plan.overLimitCount > 0 {
                chip(
                    L10n.AppDictionary.dictionaryImportBadgeOverLimit(plan.overLimitCount),
                    text: Theme.Colors.waitOrange,
                    fill: Theme.Colors.waitOrange.opacity(0.12)
                )
            }
            Spacer(minLength: 0)
        }
    }

    private func previewList(plan: UserDictionaryImport.Plan) -> some View {
        ScrollView(showsIndicators: true) {
            LazyVStack(spacing: 0) {
                ForEach(plan.candidates) { candidate in
                    if candidate.id != 0 {
                        Rectangle()
                            .fill(Theme.Colors.inkPrimary.opacity(0.06))
                            .frame(height: 1)
                    }
                    candidateRow(candidate)
                }
            }
        }
        .frame(height: 114)
        .background(Theme.Colors.mainBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .strokeBorder(Theme.Colors.inkPrimary.opacity(0.08), lineWidth: 1)
        }
    }

    private func candidateRow(_ candidate: UserDictionaryImport.Candidate) -> some View {
        let isSkipped = candidate.status != .added
        return HStack(spacing: Theme.Spacing.md) {
            Text(candidate.word)
                .font(Typography.body())
                .foregroundStyle(isSkipped ? Theme.Colors.inkMuted : Theme.Colors.inkPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(candidate.word)

            Spacer(minLength: 0)

            Text(tagLabel(for: candidate.status))
                .font(Typography.caption())
                .foregroundStyle(tagColor(for: candidate.status))
                .padding(.horizontal, Theme.Spacing.xs)
                .frame(height: 20)
                .background(
                    tagBackground(for: candidate.status),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.badge, style: .continuous)
                )
        }
        .padding(.horizontal, Theme.Spacing.md)
        .frame(maxWidth: .infinity, minHeight: 38)
    }

    // MARK: - Importing

    @ViewBuilder
    private var importingStep: some View {
        let total = model.plan?.addedCount ?? 0
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Theme.Colors.surfaceTint)
                        Capsule()
                            .fill(Theme.Colors.logoAccent)
                            .frame(width: progressWidth(in: geo.size.width, total: total))
                    }
                }
                .frame(height: 4)
                Text(L10n.AppDictionary.dictionaryImportProgressOf(model.importedCount, total))
                    .font(Typography.body())
                    .foregroundStyle(Theme.Colors.inkMuted)
                    .frame(height: 18)
            }
            .padding(.top, Theme.Spacing.sm)
        }
    }

    private func progressWidth(in availableWidth: CGFloat, total: Int) -> CGFloat {
        guard total > 0 else { return 0 }
        return availableWidth * CGFloat(model.importedCount) / CGFloat(total)
    }

    // MARK: - Done

    @ViewBuilder
    private var doneStep: some View {
        if let result = model.result {
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                Text(L10n.AppDictionary.dictionaryImportDoneNowHas(result.totalWordCount))
                if !skippedSummary(result).isEmpty { Text(skippedSummary(result)).foregroundStyle(Theme.Colors.textMuted) }
            }.font(Typography.body()).frame(minHeight: 80, alignment: .topLeading)
        }
    }

    private var doneActions: some View {
        HStack {
            Spacer()
            SVPageButton(title: L10n.AppDictionary.dictionaryImportDoneAction, primary: true) { model.finish() }
        }
    }

    // MARK: - Helpers

    private func dismissIfPossible() {
        guard model.canDismiss else { return }
        onDismiss()
    }

    private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typography.body())
                .foregroundStyle(Theme.Colors.logoAccent)
                .padding(.horizontal, Theme.Spacing.sm)
                .frame(height: 36)
        }
        .buttonStyle(.svText)
        .focusable(false)
    }

    private func chip(_ label: String, text: Color, fill: Color) -> some View {
        Text(label)
            .font(Typography.caption())
            .foregroundStyle(text)
            .padding(.horizontal, Theme.Spacing.xs)
            .frame(height: 20)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.badge, style: .continuous))
    }

    private func fileFailureText(_ failure: DictionaryImportModel.FileFailure) -> String {
        switch failure {
        case .empty:
            return L10n.AppDictionary.dictionaryImportFileErrorEmpty
        case .unreadable:
            return L10n.AppDictionary.dictionaryImportFileErrorUnreadable
        case .unsupportedFileType:
            return L10n.AppDictionary.dictionaryImportFileErrorUnsupported
        case .invalidCSV:
            return L10n.AppDictionary.dictionaryImportFileErrorInvalidCSV
        }
    }

    private func tagLabel(for status: UserDictionaryImport.CandidateStatus) -> String {
        switch status {
        case .added: return L10n.AppDictionary.dictionaryImportTagNew
        case .duplicate: return L10n.AppDictionary.dictionaryImportTagDuplicate
        case .tooLong: return L10n.AppDictionary.dictionaryImportTagTooLong
        case .overLimit: return L10n.AppDictionary.dictionaryImportTagOverLimit
        }
    }

    private func tagColor(for status: UserDictionaryImport.CandidateStatus) -> Color {
        switch status {
        case .added: return Theme.Colors.logoAccent
        case .duplicate: return Theme.Colors.inkMuted
        case .tooLong: return Theme.Colors.error
        case .overLimit: return Theme.Colors.waitOrange
        }
    }

    private func tagBackground(for status: UserDictionaryImport.CandidateStatus) -> Color {
        switch status {
        case .added: return Theme.Colors.logoAccent.opacity(0.10)
        case .duplicate: return Theme.Colors.controlTint
        case .tooLong: return Theme.Colors.error.opacity(0.12)
        case .overLimit: return Theme.Colors.waitOrange.opacity(0.12)
        }
    }

    private func doneTitle(importedCount: Int) -> String {
        if importedCount == 1 {
            return L10n.AppDictionary.dictionaryImportDoneTitleOne
        }
        return L10n.AppDictionary.dictionaryImportDoneTitleMany(importedCount)
    }

    private func skippedSummary(_ result: DictionaryImportModel.Result) -> String {
        var parts: [String] = []
        if result.duplicateCount > 0 {
            parts.append(L10n.AppDictionary.dictionaryImportDoneSkippedDuplicates(result.duplicateCount))
        }
        if result.tooLongCount > 0 {
            parts.append(L10n.AppDictionary.dictionaryImportDoneSkippedTooLong(result.tooLongCount))
        }
        if result.overLimitCount > 0 {
            parts.append(L10n.AppDictionary.dictionaryImportDoneSkippedOverLimit(result.overLimitCount))
        }
        return parts.joined(separator: " · ")
    }

    @MainActor
    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            loadFile(at: url)
        case .failure(let error):
            let cocoaError = error as NSError
            guard cocoaError.domain != NSCocoaErrorDomain || cocoaError.code != CocoaError.Code.userCancelled.rawValue else { return }
            model.markFileFailure(.unreadable)
        }
    }

    @MainActor
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard model.canDismiss, let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { [weak model] url, _ in
            Task { @MainActor [weak model] in
                guard let model else { return }
                guard let url else {
                    model.markFileFailure(.unreadable)
                    return
                }
                loadFile(at: url, into: model)
            }
        }
        return true
    }

    @MainActor
    private func loadFile(at url: URL, into model: DictionaryImportModel) {
        do {
            let text = try UserDictionaryImportFileReader().readText(at: url)
            model.load(text: text, fileName: url.lastPathComponent)
        } catch let error as UserDictionaryImportFileReader.FormatError {
            switch error {
            case .unsupportedFileType: model.markFileFailure(.unsupportedFileType)
            case .invalidCSV: model.markFileFailure(.invalidCSV)
            }
        } catch {
            model.markFileFailure(.unreadable)
        }
    }

    @MainActor
    private func loadFile(at url: URL) {
        loadFile(at: url, into: model)
    }
}
