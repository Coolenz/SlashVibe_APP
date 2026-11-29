import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Application-layer source-of-truth owner of the User Dictionary.
/// The UI only sends commands; this class does store calls + one consolidated snapshot publish.
@MainActor
public final class UserDictionaryCoordinator: ObservableObject {
    @Published public private(set) var snapshot: UserDictionarySnapshot

    private let store: any UserDictionaryStore
    private var lastDeleted: (entry: UserDictionaryEntry, index: Int)?
    private var lastImported: [UserDictionaryEntry]?

    public init(store: any UserDictionaryStore) {
        self.store = store
        self.snapshot = .empty
    }

    public func load() async throws {
        let entries = try await store.fetchEntries()
        lastDeleted = nil
        lastImported = nil
        snapshot = makeSnapshot(entries: entries)
    }

    public func addWord(_ rawWord: String) async throws {
        let entry = try await store.addWord(rawWord)
        lastDeleted = nil
        lastImported = nil
        var entries = snapshot.entries
        entries.insert(entry, at: 0)
        snapshot = makeSnapshot(entries: entries)
    }

    public func updateWord(id: Int64, rawWord: String) async throws {
        let updated = try await store.updateWord(id: id, word: rawWord)
        lastDeleted = nil
        lastImported = nil
        var entries = snapshot.entries
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            snapshot = makeSnapshot(entries: try await store.fetchEntries())
            return
        }
        entries[index] = updated
        snapshot = makeSnapshot(entries: entries)
    }

    /// Batch import: words must be the added words of the preview plan (deduplicated, valid, within capacity);
    /// no business validation here, relying on the store's per-item validation as the backstop.
    /// The whole batch is inserted at the head of the list, keeping file order within the batch; if any item fails, the already-written part is rolled back and an error is thrown.
    /// A single-word operation makes the previous batch non-undoable (see the lastImported cleanup policy).
    @discardableResult
    public func importWords(
        _ words: [String],
        onProgress: ((Int, Int) -> Void)? = nil
    ) async throws -> [UserDictionaryEntry] {
        guard !words.isEmpty else { return [] }
        var imported: [UserDictionaryEntry] = []
        imported.reserveCapacity(words.count)
        do {
            // store.addWord inserts at the head, so write in reverse order to keep file order within the batch
            for (offset, word) in words.reversed().enumerated() {
                let entry = try await store.addWord(word)
                imported.insert(entry, at: 0)
                onProgress?(offset + 1, words.count)
            }
        } catch {
            for entry in imported {
                _ = try? await store.deleteWord(id: entry.id)
            }
            throw error
        }

        lastDeleted = nil
        lastImported = imported
        var entries = snapshot.entries
        entries.insert(contentsOf: imported, at: 0)
        snapshot = makeSnapshot(entries: entries)
        return imported
    }

    public func undoLastImport() async throws {
        guard let imported = lastImported else { return }
        var entries = snapshot.entries
        for entry in imported {
            _ = try await store.deleteWord(id: entry.id)
            entries.removeAll { $0.id == entry.id }
        }
        lastImported = nil
        snapshot = makeSnapshot(entries: entries)
    }

    /// Auto-add to dictionary: learn words from the user's corrections to a transcription result and add them at the head of the dictionary.
    /// Not added: dictionary is full, word already in the dictionary, auto words the user deleted before. Returns the words added this time (may be empty).
    @discardableResult
    public func learn(from correction: DictationCorrection) async throws -> [UserDictionaryEntry] {
        let entries = try await store.fetchEntries()
        let room = UserDictionaryLimit.maxWords - entries.count
        guard room > 0 else { return [] }
        let words = DictationCorrectionLearner.learnedWords(
            from: correction,
            existingKeys: Set(entries.map { UserDictionaryWord.duplicateKey(for: $0.word) }),
            rejectedKeys: try await store.rejectedLearnedKeys())
        var learned: [UserDictionaryEntry] = []
        for word in words.prefix(room) {
            do {
                learned.append(try await store.addLearnedWord(word))
            } catch UserDictionaryError.duplicateWord {
                continue
            }
        }
        guard !learned.isEmpty else { return [] }
        lastDeleted = nil
        lastImported = nil
        // One commit: the store is the source of truth (the user may have edited the dictionary page meanwhile); learned words are already at the head.
        snapshot = makeSnapshot(entries: try await store.fetchEntries())
        return learned
    }

    public func deleteWord(id: Int64) async throws {
        guard let index = snapshot.entries.firstIndex(where: { $0.id == id }) else {
            throw UserDictionaryError.entryNotFound
        }
        let deleted = try await store.deleteWord(id: id)
        if deleted.source == .learned {
            // Deleting an auto-added word = this word should not be learned: record it so it is not auto-added back later (manual adds are unaffected).
            try await store.rejectLearnedWord(key: UserDictionaryWord.duplicateKey(for: deleted.word))
        }
        lastDeleted = (deleted, index)
        lastImported = nil

        var entries = snapshot.entries
        entries.remove(at: index)
        snapshot = makeSnapshot(entries: entries)
    }

    public func undoDelete() async throws {
        guard let lastDeleted else { return }
        let index = min(lastDeleted.index, snapshot.entries.count)
        let restored = try await store.insertWord(lastDeleted.entry.word, at: index)
        self.lastDeleted = nil

        var entries = snapshot.entries
        entries.insert(restored, at: index)
        snapshot = makeSnapshot(entries: entries)
    }

    private func makeSnapshot(entries: [UserDictionaryEntry]) -> UserDictionarySnapshot {
        UserDictionarySnapshot(
            entries: entries,
            maxWords: UserDictionaryLimit.maxWords,
            maxCharactersPerWord: UserDictionaryLimit.maxCharactersPerWord
        )
    }
}
