import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain

enum DictionaryEditorFailure: Equatable {
    case emptyWord
    case wordTooLong(limit: Int)
    case duplicateWord
    case wordLimitReached(limit: Int)
    case persistence
}

enum DictionaryToastKind: Equatable {
    case added(String)
    case updated(String)
    case deleted(String)
    case restored(String)
    case imported(Int)
    case saveFailed
    case duplicateSkipped
}

struct DictionaryToastState: Identifiable, Equatable {
    let id: UUID
    let kind: DictionaryToastKind
    let canUndo: Bool
}

struct DictionaryPageUIState: Equatable {
    var entries: [UserDictionaryEntry] = []
    var isLoading = false
    var toast: DictionaryToastState?
    /// The dictionary cannot be read: the page's empty state says "could not be read", so an empty list does not pass as "no words".
    var loadFailed = false

    static let initial = DictionaryPageUIState()
}

@MainActor
final class DictionaryPageModel: ObservableObject {
    @Published private(set) var uiState = DictionaryPageUIState.initial

    private let coordinator: UserDictionaryCoordinator
    private var lastDeletedWord: String?

    private var snapshotObservation: AnyCancellable?

    init(coordinator: UserDictionaryCoordinator) {
        self.coordinator = coordinator
        // Auto-add to dictionary adds words to the dictionary in the background: refresh along with it while the page is open.
        snapshotObservation = coordinator.$snapshot.dropFirst().sink { [weak self] snapshot in
            self?.uiState.entries = snapshot.entries
        }
    }

    func presentDuplicateSkippedToast() { presentToast(.duplicateSkipped, canUndo: false) }

    func load() async {
        uiState.isLoading = true
        defer { uiState.isLoading = false }

        do {
            try await coordinator.load()
            uiState.entries = coordinator.snapshot.entries
            uiState.loadFailed = false
        } catch {
            uiState.loadFailed = true
        }
    }

    func addWord(rawWord: String) async -> DictionaryEditorFailure? {
        do {
            try await coordinator.addWord(rawWord)
            lastDeletedWord = nil
            uiState.entries = coordinator.snapshot.entries
            presentToast(.added(UserDictionaryWord.normalize(rawWord)), canUndo: false)
            return nil
        } catch {
            return handleEditorError(error)
        }
    }

    func updateWord(id: Int64, rawWord: String) async -> DictionaryEditorFailure? {
        do {
            try await coordinator.updateWord(id: id, rawWord: rawWord)
            lastDeletedWord = nil
            uiState.entries = coordinator.snapshot.entries
            presentToast(.updated(UserDictionaryWord.normalize(rawWord)), canUndo: false)
            return nil
        } catch {
            return handleEditorError(error)
        }
    }

    func deleteWord(id: Int64) async {
        let word = uiState.entries.first(where: { $0.id == id })?.word
        do {
            try await coordinator.deleteWord(id: id)
            uiState.entries = coordinator.snapshot.entries
            if let word {
                lastDeletedWord = word
                presentToast(.deleted(word), canUndo: true)
            }
        } catch {
            presentToast(.saveFailed, canUndo: false)
        }
    }

    func undoDelete() async {
        guard let word = lastDeletedWord else { return }
        do {
            try await coordinator.undoDelete()
            lastDeletedWord = nil
            uiState.entries = coordinator.snapshot.entries
            presentToast(.restored(word), canUndo: false)
        } catch {
            presentToast(.saveFailed, canUndo: false)
        }
    }

    /// Sync the dictionary after the import dialog closes (import is driven by a sheet-scoped model).
    func refreshEntries() {
        uiState.entries = coordinator.snapshot.entries
    }

    func presentImportedToast(count: Int) {
        lastDeletedWord = nil
        presentToast(.imported(count), canUndo: true)
    }

    func presentSaveFailedToast() {
        presentToast(.saveFailed, canUndo: false)
    }

    func undoImport() async {
        do {
            try await coordinator.undoLastImport()
            uiState.entries = coordinator.snapshot.entries
        } catch {
            presentToast(.saveFailed, canUndo: false)
        }
    }

    func undoToast(kind: DictionaryToastKind) async {
        switch kind {
        case .deleted:
            await undoDelete()
        case .imported:
            await undoImport()
        case .added, .updated, .restored, .saveFailed, .duplicateSkipped:
            break
        }
    }

    func dismissToast(id: UUID) {
        guard uiState.toast?.id == id else { return }
        uiState.toast = nil
    }

    private func presentToast(_ kind: DictionaryToastKind, canUndo: Bool) {
        uiState.toast = DictionaryToastState(id: UUID(), kind: kind, canUndo: canUndo)
    }

    private func handleEditorError(_ error: Error) -> DictionaryEditorFailure {
        let failure = mapEditorError(error)
        if failure == .persistence {
            presentToast(.saveFailed, canUndo: false)
        }
        return failure
    }

    private func mapEditorError(_ error: Error) -> DictionaryEditorFailure {
        guard let dictionaryError = error as? UserDictionaryError else {
            return .persistence
        }
        switch dictionaryError {
        case .emptyWord:
            return .emptyWord
        case .wordTooLong(let limit):
            return .wordTooLong(limit: limit)
        case .duplicateWord:
            return .duplicateWord
        case .wordLimitReached(let limit):
            return .wordLimitReached(limit: limit)
        case .entryNotFound, .persistenceFailed:
            return .persistence
        }
    }
}
