import Foundation
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

@Suite("SQLiteUserDictionaryStore")
struct SQLiteUserDictionaryStoreTests {
    @Test
    func addUpdateDeleteAndFetchKeepExpectedOrder() async throws {
        let fixture = try makeFixture()

        let first = try await fixture.store.addWord("  Project   Aurora  ")
        let second = try await fixture.store.addWord("SlashVibe")
        let third = try await fixture.store.addWord("knob")

        var entries = try await fixture.store.fetchEntries()
        #expect(entries.map(\.word) == ["knob", "SlashVibe", "Project Aurora"])
        #expect(first.word == "Project Aurora")
        #expect(second.word == "SlashVibe")
        #expect(third.word == "knob")

        let updated = try await fixture.store.updateWord(id: second.id, word: "SlashVibe Desktop")
        #expect(updated.word == "SlashVibe Desktop")
        entries = try await fixture.store.fetchEntries()
        #expect(entries.map(\.word) == ["knob", "SlashVibe Desktop", "Project Aurora"])

        let deleted = try await fixture.store.deleteWord(id: second.id)
        #expect(deleted.word == "SlashVibe Desktop")
        entries = try await fixture.store.fetchEntries()
        #expect(entries.map(\.word) == ["knob", "Project Aurora"])
    }

    @Test
    func enforcesDuplicateCaseInsensitive() async throws {
        let fixture = try makeFixture()
        _ = try await fixture.store.addWord("SlashVibe")

        do {
            _ = try await fixture.store.addWord("slashvibe")
            Issue.record("Expected duplicateWord error")
        } catch let error as UserDictionaryError {
            #expect(error == .duplicateWord)
        }
    }

    @Test
    func enforcesWordLimitWhileStillAllowingEditsAndDeletes() async throws {
        let fixture = try makeFixture()

        for index in 0..<UserDictionaryLimit.maxWords {
            _ = try await fixture.store.addWord("word-\(index)")
        }

        do {
            _ = try await fixture.store.addWord("overflow")
            Issue.record("Expected wordLimitReached error")
        } catch let error as UserDictionaryError {
            #expect(error == .wordLimitReached(limit: UserDictionaryLimit.maxWords))
        }

        let last = try await fixture.store.fetchEntries().last
        let updated = try await fixture.store.updateWord(id: try #require(last?.id), word: "edited")
        #expect(updated.word == "edited")
        _ = try await fixture.store.deleteWord(id: updated.id)
    }

    @Test
    func insertAtArbitraryIndexSupportsUndo() async throws {
        let fixture = try makeFixture()
        _ = try await fixture.store.addWord("A")
        let b = try await fixture.store.addWord("B")
        _ = try await fixture.store.addWord("C")

        let deleted = try await fixture.store.deleteWord(id: b.id)
        #expect(deleted.word == "B")

        let restored = try await fixture.store.insertWord("B", at: 1)
        #expect(restored.word == "B")
        #expect(try await fixture.store.fetchEntries().map(\.word) == ["C", "B", "A"])
    }

    @Test
    func statsAndDictionaryShareOneDatabaseFile() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("slashvibe-shared-\(UUID().uuidString).sqlite")
        let database = try AppSQLiteDatabase(databaseURL: url)
        let stats = SQLiteUsageStatsStore(database: database)
        let dictionary = SQLiteUserDictionaryStore(database: database)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_772_000_000)
        try await stats.recordVoiceSession(at: now, duration: 1, wordCount: 1)
        _ = try await dictionary.addWord("SlashVibe")

        #expect(try await stats.monthlyStats(at: now).voiceSessionCount == 1)
        #expect(try await dictionary.fetchHotWords() == ["SlashVibe"])
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    private func makeFixture() throws -> (database: AppSQLiteDatabase, store: SQLiteUserDictionaryStore) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictionary-\(UUID().uuidString).sqlite")
        let database = try AppSQLiteDatabase(databaseURL: url)
        let store = SQLiteUserDictionaryStore(database: database)
        return (database, store)
    }
}
