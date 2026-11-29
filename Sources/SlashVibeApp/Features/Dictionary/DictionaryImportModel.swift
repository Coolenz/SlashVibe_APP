import Combine
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// The page and the file dialog share the import preview and selection state; business writes are executed by the dictionary coordinator.
@MainActor
final class DictionaryImportModel: ObservableObject {
    enum Step: Equatable {
        case select
        case format
        case review
        case importing
        case done
    }

    enum FileFailure: Equatable {
        case empty
        case unreadable
        case unsupportedFileType
        case invalidCSV
    }

    struct Result: Equatable {
        let importedCount: Int
        let duplicateCount: Int
        let tooLongCount: Int
        let overLimitCount: Int
        let totalWordCount: Int
    }

    static let sampleFileName = "team-vocabulary.txt"
    /// Demo data: 9 new words + 2 duplicating the demo dictionary + 1 overlong.
    static let sampleText = """
    Kubernetes
    SlashVibe
    pull request
    refactor
    hotfix
    release notes
    accessibility
    localization
    follow-up
    retroactive
    supercalifragilisticexpialidocious
    voice dictation
    """

    enum SelectionFailure: Equatable {
        case overCapacity(remaining: Int)
        case duplicatesChanged
    }

    struct UIState: Equatable {
        var step: Step = .select
        var fileFailure: FileFailure?
        var plan: UserDictionaryImport.Plan?
        var selectedCandidateIDs: Set<Int> = []
        var remainingCapacity = 0
        var selectionFailure: SelectionFailure?
        var importedCount = 0
        var result: Result?
    }

    @Published private(set) var uiState = UIState()

    var step: Step { uiState.step }
    var fileFailure: FileFailure? { uiState.fileFailure }
    var plan: UserDictionaryImport.Plan? { uiState.plan }
    var importedCount: Int { uiState.importedCount }
    var result: Result? { uiState.result }
    var selectedCandidateIDs: Set<Int> { uiState.selectedCandidateIDs }
    var selectedCount: Int { selectedCandidateIDs.count }
    var remainingCapacity: Int { uiState.remainingCapacity }
    var selectionFailure: SelectionFailure? { uiState.selectionFailure }
    var selectableCandidates: [UserDictionaryImport.Candidate] {
        plan?.candidates.filter { $0.status == .added || $0.status == .overLimit } ?? []
    }
    var selectedWords: [String] {
        selectableCandidates.filter { selectedCandidateIDs.contains($0.id) }.map(\.word)
    }
    var canImport: Bool {
        step == .review && selectedCount > 0 && selectedCount <= remainingCapacity
            && selectionFailure == nil
    }

    var onFinish: ((Result) -> Void)?
    var onFailure: (() -> Void)?

    private let coordinator: UserDictionaryCoordinator
    private var snapshotSubscription: AnyCancellable?

    init(coordinator: UserDictionaryCoordinator) {
        self.coordinator = coordinator
        snapshotSubscription = coordinator.$snapshot
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.step == .review else { return }
                var next = self.uiState
                self.refreshSelectionValidation(&next)
                if next != self.uiState { self.uiState = next }
            }
    }

    var canDismiss: Bool { step != .importing }

    func load(text: String, fileName: String) {
        guard canDismiss else { return }
        let snapshot = coordinator.snapshot
        let remaining = max(0, snapshot.maxWords - snapshot.entries.count)
        let plan = UserDictionaryImport.makePlan(
            fileName: fileName,
            text: text,
            existingWords: snapshot.entries.map(\.word),
            remainingCapacity: remaining
        )
        guard !plan.candidates.isEmpty else {
            markFileFailure(.empty)
            return
        }
        let selectedIDs = Set(plan.candidates.filter { $0.status == .added || $0.status == .overLimit }.map(\.id))
        var next = UIState(step: .review, plan: plan, selectedCandidateIDs: selectedIDs, remainingCapacity: remaining)
        refreshSelectionValidation(&next)
        uiState = next
    }

    func markFileFailure(_ failure: FileFailure) {
        guard canDismiss else { return }
        uiState = UIState(fileFailure: failure)
    }

    func clearFile() {
        guard canDismiss else { return }
        uiState = UIState()
    }

    func loadSample() {
        load(text: Self.sampleText, fileName: Self.sampleFileName)
    }

    func showFormat() {
        guard canDismiss else { return }
        uiState.step = .format
    }

    func showSelect() {
        guard canDismiss else { return }
        uiState.step = .select
    }

    func toggleCandidate(id: Int) {
        guard step == .review, selectableCandidates.contains(where: { $0.id == id }) else { return }
        var next = uiState
        if !next.selectedCandidateIDs.insert(id).inserted {
            next.selectedCandidateIDs.remove(id)
        }
        refreshSelectionValidation(&next)
        uiState = next
    }

    func startImport() {
        guard step == .review, let plan, selectedCount > 0 else { return }
        var next = uiState
        refreshSelectionValidation(&next)
        guard next.selectionFailure == nil else {
            uiState = next
            return
        }
        let words = selectedWords
        next.step = .importing
        next.importedCount = 0
        uiState = next
        Task {
            var current = uiState
            refreshSelectionValidation(&current)
            guard current.selectionFailure == nil else {
                current.step = .review
                uiState = current
                return
            }
            do {
                let entries = try await coordinator.importWords(words) { imported, _ in
                    self.uiState.importedCount = imported
                }
                var finished = uiState
                finished.result = Result(
                    importedCount: entries.count,
                    duplicateCount: plan.duplicateCount,
                    tooLongCount: plan.tooLongCount,
                    overLimitCount: 0,
                    totalWordCount: coordinator.snapshot.entries.count
                )
                finished.step = .done
                uiState = finished
            } catch {
                var failed = uiState
                failed.step = .review
                refreshSelectionValidation(&failed)
                uiState = failed
                onFailure?()
            }
        }
    }

    private func refreshSelectionValidation(_ state: inout UIState) {
        let snapshot = coordinator.snapshot
        state.remainingCapacity = max(0, snapshot.maxWords - snapshot.entries.count)
        let existingKeys = Set(snapshot.entries.map { UserDictionaryWord.duplicateKey(for: $0.word) })
        let words = (state.plan?.candidates ?? []).filter { state.selectedCandidateIDs.contains($0.id) }.map(\.word)
        if words.contains(where: { existingKeys.contains(UserDictionaryWord.duplicateKey(for: $0)) }) {
            state.selectionFailure = .duplicatesChanged
        } else if state.selectedCandidateIDs.count > state.remainingCapacity {
            state.selectionFailure = .overCapacity(remaining: state.remainingCapacity)
        } else {
            state.selectionFailure = nil
        }
    }

    /// Done page confirmation: hands the result back to the page (the page handles the toast and the undo entry).
    func finish() {
        guard let result else { return }
        onFinish?(result)
    }
}
