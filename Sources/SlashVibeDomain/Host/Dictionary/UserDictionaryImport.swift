import Foundation

/// File parsing and candidate-word classification for bulk import.
/// Pure functions, no database access and no I/O: existing words and remaining capacity are passed in by the caller,
/// guaranteeing "preview equals result" -- the classification seen on the confirmation page is what happens at commit.
public enum UserDictionaryImport {

    public enum CandidateStatus: Sendable, Equatable {
        /// Will be added
        case added
        /// Duplicates a word already in the dictionary or earlier in the file
        case duplicate
        /// Exceeds the per-word character limit
        case tooLong
        /// Remaining dictionary capacity is insufficient
        case overLimit
    }

    public struct Candidate: Identifiable, Sendable, Equatable {
        /// Sequence number within the file (non-empty lines), used for list diffing
        public let id: Int
        public let word: String
        public let status: CandidateStatus

        public init(id: Int, word: String, status: CandidateStatus) {
            self.id = id
            self.word = word
            self.status = status
        }
    }

    public struct Plan: Sendable, Equatable {
        public let fileName: String
        public let candidates: [Candidate]

        public init(fileName: String, candidates: [Candidate]) {
            self.fileName = fileName
            self.candidates = candidates
        }

        /// Words to commit for import, keeping file order
        public var addedWords: [String] {
            candidates.filter { $0.status == .added }.map(\.word)
        }

        public var addedCount: Int { candidates.filter { $0.status == .added }.count }
        public var duplicateCount: Int { candidates.filter { $0.status == .duplicate }.count }
        public var tooLongCount: Int { candidates.filter { $0.status == .tooLong }.count }
        public var overLimitCount: Int { candidates.filter { $0.status == .overLimit }.count }
    }

    /// Classification priority: invalid words (too long) come before duplicate checks, so duplicate over-long words within the same file are both marked tooLong;
    /// duplicates include both conflicts with existing dictionary words and duplicates within the file; capacity is consumed only by added status.
    public static func makePlan(
        fileName: String,
        text: String,
        existingWords: [String],
        remainingCapacity: Int
    ) -> Plan {
        var seenKeys = Set(existingWords.map(UserDictionaryWord.duplicateKey(for:)))
        let capacity = max(0, remainingCapacity)
        var addedCount = 0
        var candidates: [Candidate] = []

        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let word = UserDictionaryWord.normalize(String(rawLine))
            guard !word.isEmpty else { continue }
            let key = UserDictionaryWord.duplicateKey(for: word)
            let status: CandidateStatus
            if word.count > UserDictionaryLimit.maxCharactersPerWord {
                status = .tooLong
            } else if seenKeys.contains(key) {
                status = .duplicate
            } else if addedCount >= capacity {
                status = .overLimit
            } else {
                status = .added
                addedCount += 1
            }
            seenKeys.insert(key)
            candidates.append(
                Candidate(id: candidates.count, word: word, status: status)
            )
        }
        return Plan(fileName: fileName, candidates: candidates)
    }
}

public enum UserDictionaryImportFileError: Error, Sendable, Equatable {
    case unreadable
}
