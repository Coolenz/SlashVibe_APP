import Foundation
import Testing
@testable import SlashVibeApp
import SlashVibeApplication
import SlashVibeDomain

@Suite("DictionaryImportSelection")
@MainActor
struct DictionaryImportSelectionTests {
    @Test
    func candidatesIncludeOverCapacityButExcludeDuplicatesAndTooLong() async throws {
        let (model, _) = try await fixture(seed: ["existing"], capacityRemaining: 1)
        model.load(text: "existing\nALPHA\nalpha\nbeta\n" + String(repeating: "x", count: 31), fileName: "words.txt")
        #expect(model.selectableCandidates.map(\.word) == ["ALPHA", "beta"])
        #expect(model.plan?.duplicateCount == 2)
        #expect(model.plan?.tooLongCount == 1)
        #expect(model.selectedCount == 2)
        #expect(!model.canImport)
        model.toggleCandidate(id: 1)
        #expect(model.selectedWords == ["beta"])
        #expect(model.canImport)
    }

    @Test
    func overCapacityIsNotSilentlyTruncated() async throws {
        let (model, coordinator) = try await fixture(capacityRemaining: 1)
        model.load(text: "alpha\nbeta", fileName: "words.txt")
        #expect(!model.canImport)
        #expect(model.selectionFailure == .overCapacity(remaining: 1))
        model.startImport()
        await Task.yield()
        #expect(model.step == .review)
        #expect(model.selectedCount == 2)
        #expect(!coordinator.snapshot.entries.contains { $0.word == "alpha" || $0.word == "beta" })
        model.toggleCandidate(id: 0)
        #expect(model.canImport)
        #expect(model.selectedWords == ["beta"])
    }

    @Test
    func currentCapacityIsRecheckedAndSelectionPreserved() async throws {
        let (model, coordinator) = try await fixture(capacityRemaining: 2)
        model.load(text: "alpha\nbeta", fileName: "a.txt")
        try await coordinator.addWord("external")
        model.startImport()
        #expect(model.selectionFailure == .overCapacity(remaining: 1))
        #expect(model.selectedWords == ["alpha", "beta"])
        #expect(model.step == .review)
        #expect(!coordinator.snapshot.entries.contains { $0.word == "alpha" })
    }

    @Test
    func newlyExistingSelectedWordRequiresAdjustmentInsteadOfSilentSkip() async throws {
        let (model, coordinator) = try await fixture()
        model.load(text: "alpha\nbeta", fileName: "a.txt")
        try await coordinator.addWord("ALPHA")
        model.startImport()
        #expect(model.selectionFailure == .duplicatesChanged)
        #expect(model.selectedCount == 2)
        model.toggleCandidate(id: 0)
        #expect(model.canImport)
        #expect(model.selectedWords == ["beta"])
    }

    @Test
    func onlySelectedWordsCommitInFileOrderAndDoubleSubmitDoesNotDuplicate() async throws {
        let (model, coordinator) = try await fixture()
        model.load(text: "alpha\nbeta\ngamma", fileName: "a.csv")
        model.toggleCandidate(id: 1)
        model.startImport()
        #expect(!model.canDismiss)
        model.startImport()
        model.clearFile()
        model.load(text: "wrong", fileName: "b.txt")
        #expect(model.step == .importing)
        for _ in 0..<100 where model.step == .importing {
            await Task.yield()
        }
        #expect(model.step == .done)
        #expect(coordinator.snapshot.entries.map(\.word) == ["alpha", "gamma"])
        #expect(model.result?.importedCount == 2)
    }

    private func fixture(seed: [String] = [], capacityRemaining: Int = UserDictionaryLimit.maxWords) async throws -> (DictionaryImportModel, UserDictionaryCoordinator) {
        let filler = max(0, UserDictionaryLimit.maxWords - capacityRemaining - seed.count)
        let store = SelectionStore(words: seed + (0..<filler).map { "seed\($0)" })
        let coordinator = UserDictionaryCoordinator(store: store)
        try await coordinator.load()
        return (DictionaryImportModel(coordinator: coordinator), coordinator)
    }
}

actor SelectionStore: UserDictionaryStore {
    private var entries: [UserDictionaryEntry]
    private var nextID: Int64

    init(words: [String]) {
        entries = words.enumerated().map { offset, word in
            UserDictionaryEntry(id: Int64(offset), word: word, createdAt: .distantPast, updatedAt: .distantPast)
        }
        nextID = Int64(words.count)
    }

    func fetchEntries() async throws -> [UserDictionaryEntry] { entries }

    func addWord(_ word: String) async throws -> UserDictionaryEntry {
        if let error = UserDictionaryWord.validationError(for: word, existingKeys: Set(entries.map { UserDictionaryWord.duplicateKey(for: $0.word) })) {
            throw error
        }
        guard entries.count < UserDictionaryLimit.maxWords else {
            throw UserDictionaryError.wordLimitReached(limit: UserDictionaryLimit.maxWords)
        }
        return try await insertWord(word, at: 0)
    }

    func insertWord(_ word: String, at index: Int) async throws -> UserDictionaryEntry {
        let entry = UserDictionaryEntry(id: nextID, word: word, createdAt: .distantPast, updatedAt: .distantPast)
        nextID += 1
        entries.insert(entry, at: index)
        return entry
    }

    func updateWord(id: Int64, word: String) async throws -> UserDictionaryEntry {
        throw UserDictionaryError.persistenceFailed
    }

    func deleteWord(id: Int64) async throws -> UserDictionaryEntry {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw UserDictionaryError.entryNotFound }
        return entries.remove(at: index)
    }
}
