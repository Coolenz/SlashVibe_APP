import Combine
import Foundation
import Testing
import SlashVibeApplication
import SlashVibeDomain

@Suite
@MainActor
struct UserDictionaryAutoLearnTests {
    @Test func learnedWordsGoToTheTopMarkedLearnedAndPublishOnce() async throws {
        let store = LearningStore()
        let coordinator = UserDictionaryCoordinator(store: store)
        try await coordinator.addWord("manual")
        var publishes = 0
        let cancellable = coordinator.$snapshot.dropFirst().sink { _ in publishes += 1 }
        let learned = try await coordinator.learn(from: DictationCorrection(original: "ask Shunade about it", corrected: "ask Sinead about it"))
        cancellable.cancel()
        #expect(learned.map(\.word) == ["Sinead"])
        #expect(coordinator.snapshot.entries.map(\.word) == ["Sinead", "manual"])
        #expect(coordinator.snapshot.entries.first?.source == .learned)
        #expect(publishes == 1)
    }

    @Test func deletingALearnedWordStopsItComingBack() async throws {
        let store = LearningStore()
        let coordinator = UserDictionaryCoordinator(store: store)
        let correction = DictationCorrection(original: "ask Shunade about it", corrected: "ask Sinead about it")
        let id = try #require(try await coordinator.learn(from: correction).first?.id)
        try await coordinator.deleteWord(id: id)
        #expect(try await coordinator.learn(from: correction).isEmpty)
        // Manual add is unaffected.
        try await coordinator.addWord("Sinead")
        #expect(coordinator.snapshot.entries.map(\.word) == ["Sinead"])
    }

    @Test func aFullDictionaryLearnsNothing() async throws {
        let store = LearningStore()
        for index in 0..<UserDictionaryLimit.maxWords { _ = try await store.addWord("word\(index)") }
        let coordinator = UserDictionaryCoordinator(store: store)
        #expect(try await coordinator.learn(from: DictationCorrection(original: "ask Shunade", corrected: "ask Sinead")).isEmpty)
    }
}

actor LearningStore: UserDictionaryStore {
    private var entries: [UserDictionaryEntry] = []
    private var rejected: Set<String> = []
    private var nextID: Int64 = 1

    func fetchEntries() async throws -> [UserDictionaryEntry] { entries }
    func addWord(_ word: String) async throws -> UserDictionaryEntry { try insert(word, at: 0, source: .manual) }
    func insertWord(_ word: String, at index: Int) async throws -> UserDictionaryEntry { try insert(word, at: index, source: .manual) }
    func addLearnedWord(_ word: String) async throws -> UserDictionaryEntry { try insert(word, at: 0, source: .learned) }
    func rejectedLearnedKeys() async throws -> Set<String> { rejected }
    func rejectLearnedWord(key: String) async throws { rejected.insert(key) }
    func updateWord(id: Int64, word: String) async throws -> UserDictionaryEntry { throw UserDictionaryError.entryNotFound }
    func deleteWord(id: Int64) async throws -> UserDictionaryEntry {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { throw UserDictionaryError.entryNotFound }
        return entries.remove(at: index)
    }

    private func insert(_ word: String, at index: Int, source: UserDictionaryEntry.Origin) throws -> UserDictionaryEntry {
        let keys = Set(entries.map { UserDictionaryWord.duplicateKey(for: $0.word) })
        if let error = UserDictionaryWord.validationError(for: word, existingKeys: keys) { throw error }
        let entry = UserDictionaryEntry(id: nextID, word: UserDictionaryWord.normalize(word), createdAt: .now, updatedAt: .now, source: source)
        nextID += 1
        entries.insert(entry, at: min(index, entries.count))
        return entry
    }
}
