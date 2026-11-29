import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

@Suite("UserDictionaryCoordinatorImport")
@MainActor
struct UserDictionaryCoordinatorImportTests {

    @Test
    func importWordsInsertsBatchAtFrontKeepingFileOrder() async throws {
        let store = ImportMockStore(seedWords: ["seed"])
        let coordinator = UserDictionaryCoordinator(store: store)
        try await coordinator.load()

        let imported = try await coordinator.importWords(["alpha", "beta", "gamma"])

        #expect(imported.map(\.word) == ["alpha", "beta", "gamma"])
        #expect(coordinator.snapshot.entries.map(\.word) == ["alpha", "beta", "gamma", "seed"])
        #expect(try await store.fetchEntries().map(\.word) == coordinator.snapshot.entries.map(\.word))
    }

    @Test
    func undoLastImportRemovesWholeBatch() async throws {
        let store = ImportMockStore(seedWords: ["seed"])
        let coordinator = UserDictionaryCoordinator(store: store)
        try await coordinator.load()
        try await coordinator.importWords(["alpha", "beta"])

        try await coordinator.undoLastImport()

        #expect(coordinator.snapshot.entries.map(\.word) == ["seed"])
        #expect(try await store.fetchEntries().map(\.word) == ["seed"])

        // Undoing again is a no-op
        try await coordinator.undoLastImport()
        #expect(coordinator.snapshot.entries.map(\.word) == ["seed"])
    }

    /// Bulk undo is invalidated by a single operation or a reload (both invalidation paths kept).
    @Test(arguments: [true, false])
    func batchUndoInvalidatedBySingleWordOperationOrReload(singleWordOperation: Bool) async throws {
        let store = ImportMockStore()
        let coordinator = UserDictionaryCoordinator(store: store)
        try await coordinator.load()
        try await coordinator.importWords(["alpha"])
        if singleWordOperation {
            try await coordinator.addWord("manual")
        } else {
            try await coordinator.load()
        }

        try await coordinator.undoLastImport()

        #expect(coordinator.snapshot.entries.map(\.word) == (singleWordOperation ? ["manual", "alpha"] : ["alpha"]))
    }

    @Test
    func failedImportRollsBackAlreadyInsertedWords() async throws {
        let store = ImportMockStore(failAfterCount: 2)
        let coordinator = UserDictionaryCoordinator(store: store)
        try await coordinator.load()

        await #expect(throws: UserDictionaryError.persistenceFailed) {
            try await coordinator.importWords(["a", "b", "c", "d"])
        }

        #expect(coordinator.snapshot.entries.isEmpty)
        #expect(try await store.fetchEntries().isEmpty)
    }
}

actor ImportMockStore: UserDictionaryStore {
    private var entries: [UserDictionaryEntry] = []
    private var nextID: Int64 = 1
    private let now = Date(timeIntervalSince1970: 1_772_000_000)
    private var failAfterCount: Int?

    init(seedWords: [String] = [], failAfterCount: Int? = nil) {
        self.failAfterCount = failAfterCount
        for word in seedWords {
            entries.append(
                UserDictionaryEntry(id: nextID, word: word, createdAt: now, updatedAt: now)
            )
            nextID += 1
        }
    }

    func fetchEntries() async throws -> [UserDictionaryEntry] {
        entries
    }

    func addWord(_ word: String) async throws -> UserDictionaryEntry {
        if let failAfterCount, entries.count >= failAfterCount {
            throw UserDictionaryError.persistenceFailed
        }
        return try await insertWord(word, at: 0)
    }

    func insertWord(_ word: String, at index: Int) async throws -> UserDictionaryEntry {
        let normalized = UserDictionaryWord.normalize(word)
        let entry = UserDictionaryEntry(
            id: nextID,
            word: normalized,
            createdAt: now,
            updatedAt: now
        )
        nextID += 1
        entries.insert(entry, at: min(max(0, index), entries.count))
        return entry
    }

    func updateWord(id: Int64, word: String) async throws -> UserDictionaryEntry {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw UserDictionaryError.entryNotFound
        }
        let updated = UserDictionaryEntry(
            id: id,
            word: UserDictionaryWord.normalize(word),
            createdAt: entries[index].createdAt,
            updatedAt: now
        )
        entries[index] = updated
        return updated
    }

    func deleteWord(id: Int64) async throws -> UserDictionaryEntry {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw UserDictionaryError.entryNotFound
        }
        return entries.remove(at: index)
    }
}
