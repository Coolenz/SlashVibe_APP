import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

@Suite("UserDictionaryCoordinator")
@MainActor
struct UserDictionaryCoordinatorTests {
    @Test
    func loadAndCommandsCommitConsolidatedSnapshots() async throws {
        let store = MockUserDictionaryStore()
        let coordinator = UserDictionaryCoordinator(store: store)

        try await coordinator.load()
        #expect(coordinator.snapshot.entries.isEmpty)

        try await coordinator.addWord("one")
        try await coordinator.addWord("two")
        #expect(coordinator.snapshot.entries.map(\.word) == ["two", "one"])

        let firstID = try #require(coordinator.snapshot.entries.first?.id)
        try await coordinator.updateWord(id: firstID, rawWord: "two updated")
        #expect(coordinator.snapshot.entries.map(\.word) == ["two updated", "one"])

        let secondID = try #require(coordinator.snapshot.entries.last?.id)
        try await coordinator.deleteWord(id: secondID)
        #expect(coordinator.snapshot.entries.map(\.word) == ["two updated"])

        try await coordinator.undoDelete()
        #expect(coordinator.snapshot.entries.map(\.word) == ["two updated", "one"])
    }
}

actor MockUserDictionaryStore: UserDictionaryStore {
    private var entries: [UserDictionaryEntry] = []
    private var nextID: Int64 = 1
    private let now = Date(timeIntervalSince1970: 1_772_000_000)

    func fetchEntries() async throws -> [UserDictionaryEntry] {
        entries
    }

    func addWord(_ word: String) async throws -> UserDictionaryEntry {
        try await insertWord(word, at: 0)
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
