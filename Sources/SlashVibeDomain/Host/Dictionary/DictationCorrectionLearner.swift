import Foundation

/// One edit the user made to pasted transcription text: `original` is the text that was pasted, `corrected` is the same span after the user finished editing.
public struct DictationCorrection: Sendable, Equatable {
    public let original: String
    public let corrected: String

    public init(original: String, corrected: String) {
        self.original = original
        self.corrected = corrected
    }
}

/// Finds the words worth adding to the dictionary from the user's corrections to a transcription result (automatically added to the dictionary).
///
/// Approach follows open-source dictation tools: OpenWhispr `correctionLearner` (word alignment, a change over half counts as a rewrite, short and common words are not learned,
/// edit-distance threshold) and VoiceInk Auto Learn (at most 3 per edit, word-form changes do not count as corrections). Both tokenize on spaces only,
/// which does not work for Chinese; here the text is split into "Latin words / single Chinese characters" before alignment, and a Chinese correction then uses the system tokenizer to find the word it falls in.
public enum DictationCorrectionLearner {
    /// Maximum number of words learned from a single edit.
    public static let maxWordsPerCorrection = 3
    /// If the share of replaced words (by character for Chinese) in the original exceeds this ratio, it is treated as a rewrite and nothing is learned.
    static let rewriteRatio = 0.5
    /// Latin words: if edit distance between old and new word / length of the longer exceeds this, it is not a mishearing but a different word.
    static let latinDistanceRatio = 0.65
    /// Maximum length in characters of a learned Chinese word; anything longer is not a single word.
    static let cjkPhraseMax = 6

    /// - Parameters:
    ///   - existingKeys: dedup keys of words already in the dictionary (`UserDictionaryWord.duplicateKey`).
    ///   - rejectedKeys: dedup keys of auto words the user has deleted; they are not learned again.
    public static func learnedWords(from correction: DictationCorrection,
                                    existingKeys: Set<String> = [],
                                    rejectedKeys: Set<String> = []) -> [String] {
        let original = correction.original, corrected = correction.corrected
        guard !original.isEmpty, !corrected.isEmpty, original != corrected else { return [] }
        let a = tokens(in: original), b = tokens(in: corrected)
        let aWords = a.filter { $0.kind != .separator }, bWords = b.filter { $0.kind != .separator }
        guard !aWords.isEmpty, !bWords.isEmpty else { return [] }

        let hunks = substitutions(a: aWords, b: bWords)
        let removedTokens = hunks.reduce(0) { $0 + $1.removed.count }
        guard Double(removedTokens) <= Double(aWords.count) * rewriteRatio else { return [] }

        var seen = existingKeys.union(rejectedKeys)
        var learned: [String] = []
        for hunk in hunks.flatMap(splitLongLatinHunk) {
            guard let word = candidate(hunk, in: corrected, words: bWords) else { continue }
            let key = UserDictionaryWord.duplicateKey(for: word)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            learned.append(word)
            if learned.count == maxWordsPerCorrection { break }
        }
        return learned
    }

    // MARK: - Tokenization

    enum Kind: Equatable { case latin, cjk, separator }

    struct Token: Equatable {
        let text: String
        let kind: Kind
        /// Range in the original string (offset counted in Character).
        let start: Int
        let end: Int
        /// Compared as-is during alignment: a case-only change (github → GitHub) also counts as a correction, and whether it is worth learning is decided by the filter rules.
        var key: String { text }
    }

    /// Latin letters, digits, hyphens and apostrophes join into one word; each Chinese character (and kana, Hangul) is a word on its own; everything else is a separator.
    static func tokens(in text: String) -> [Token] {
        var result: [Token] = []
        var current = "", currentStart = 0
        func flush(_ index: Int) {
            guard !current.isEmpty else { return }
            result.append(Token(text: current, kind: .latin, start: currentStart, end: index))
            current = ""
        }
        for (index, character) in text.enumerated() {
            if isCJK(character) {
                flush(index)
                result.append(Token(text: String(character), kind: .cjk, start: index, end: index + 1))
            } else if character.isLetter || character.isNumber || ((character == "-" || character == "'" || character == "’") && !current.isEmpty) {
                if current.isEmpty { currentStart = index }
                current.append(character)
            } else {
                flush(index)
                result.append(Token(text: String(character), kind: .separator, start: index, end: index + 1))
            }
        }
        flush(text.count)
        return result.map { token in
            // A trailing hyphen or apostrophe is not part of the word ("GitHub's" is kept, "word-" loses its tail).
            guard token.kind == .latin, let last = token.text.last, last == "-" || last == "'" || last == "’" else { return token }
            return Token(text: String(token.text.dropLast()), kind: .latin, start: token.start, end: token.end - 1)
        }
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FA1F: true
            default: false
            }
        }
    }

    // MARK: - Alignment

    struct Hunk {
        let removed: [Token]
        let inserted: [Token]
        /// Index range of the inserted part in the word sequence of the edited text.
        let insertedRange: Range<Int>
    }

    /// Longest common subsequence by word, extracting the replacement of "one span deleted, immediately followed by one span inserted" (pure insertions or deletions do not count as corrections).
    static func substitutions(a: [Token], b: [Token]) -> [Hunk] {
        let m = a.count, n = b.count
        guard m * n <= 4_000_000 else { return [] }
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                dp[i][j] = a[i].key == b[j].key ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var hunks: [Hunk] = []
        var i = 0, j = 0
        var removed: [Token] = [], inserted: [Token] = [], insertedStart = 0
        func close() {
            if !removed.isEmpty, !inserted.isEmpty {
                hunks.append(Hunk(removed: removed, inserted: inserted, insertedRange: insertedStart..<(insertedStart + inserted.count)))
            }
            removed = []; inserted = []
        }
        while i < m || j < n {
            if i < m, j < n, a[i].key == b[j].key {
                close(); i += 1; j += 1
            } else if j < n, i == m || dp[i][j + 1] >= dp[i + 1][j] {
                if inserted.isEmpty { insertedStart = j }
                inserted.append(b[j]); j += 1
            } else {
                removed.append(a[i]); i += 1
            }
        }
        close()
        return hunks
    }

    /// Maximum number of words in a learned Latin phrase (e.g. "Claude Code").
    static let maxLatinPhraseWords = 3

    /// When many English words were changed in a row and the word counts before and after are equal, pair the words one by one (each judged on its own) instead of treating them as one long phrase.
    static func splitLongLatinHunk(_ hunk: Hunk) -> [Hunk] {
        guard hunk.removed.count == hunk.inserted.count, hunk.inserted.count > maxLatinPhraseWords,
              hunk.inserted.allSatisfy({ $0.kind == .latin }) else { return [hunk] }
        return hunk.inserted.indices.map { offset in
            Hunk(removed: [hunk.removed[offset]], inserted: [hunk.inserted[offset]],
                 insertedRange: (hunk.insertedRange.lowerBound + offset)..<(hunk.insertedRange.lowerBound + offset + 1))
        }
    }

    // MARK: - Word extraction and filtering

    static func candidate(_ hunk: Hunk, in corrected: String, words: [Token]) -> String? {
        let hasCJK = hunk.inserted.contains { $0.kind == .cjk }
        let characters = Array(corrected)
        let start = words[hunk.insertedRange.lowerBound].start
        let end = words[hunk.insertedRange.upperBound - 1].end
        let removedText = hunk.removed.map(\.text).joined(separator: " ")

        if hasCJK {
            // Replaced by a span whose length differs a lot: most likely a rewrite rather than a mishearing.
            let removedCount = hunk.removed.reduce(0) { $0 + $1.text.count }
            let insertedCount = hunk.inserted.reduce(0) { $0 + $1.text.count }
            guard insertedCount <= removedCount * 2 + 1, removedCount <= insertedCount * 2 + 1 else { return nil }
            guard let span = cjkWordSpan(start..<end, in: corrected) else { return nil }
            let word = UserDictionaryWord.normalize(String(characters[span]))
            guard word.count <= UserDictionaryLimit.maxCharactersPerWord, word.filter(isCJK).count >= 2 else { return nil }
            return word
        }

        let word = UserDictionaryWord.normalize(String(characters[start..<end]))
        guard hunk.inserted.count <= maxLatinPhraseWords, word.count >= 3, word.count <= UserDictionaryLimit.maxCharactersPerWord,
              word.contains(where: { $0.isLetter }), !commonWords.contains(word.lowercased()) else { return nil }
        let squashedOld = removedText.lowercased().filter { !$0.isWhitespace }
        let squashedNew = word.lowercased().filter { !$0.isWhitespace }
        if squashedOld == squashedNew {
            // Only case or spacing changed: brand spellings (github → GitHub, iphone → iPhone, api → API) and joined words (open whisper →
            // OpenWhispr) are worth learning; capitalizing only the first letter of a sentence (please → Please) is a formatting change and is not learned.
            let joined = word.count != removedText.count
            let innerUppercase = word.dropFirst().contains(where: { $0.isUppercase })
            return joined || innerUppercase ? word : nil
        }
        guard !isInflection(squashedOld, squashedNew) else { return nil }
        let distance = editDistance(Array(squashedOld), Array(squashedNew))
        guard Double(distance) / Double(max(squashedOld.count, squashedNew.count)) <= latinDistanceRatio else { return nil }
        return word
    }

    /// Which word a Chinese correction falls on: use the system tokenizer (Foundation `.byWords`, which supports Chinese) to find the word containing the change.
    /// Names and terms missing from the system dictionary get split into single characters (e.g. a two-character name or a two-character term), which is exactly the kind of word to learn:
    /// merge in adjacent single-character segments; if that is still under two characters, also merge the immediately adjacent short word (at most 3 characters).
    static func cjkWordSpan(_ changed: Range<Int>, in text: String) -> Range<Int>? {
        var segments: [Range<Int>] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, range, _, _ in
            let lower = text.distance(from: text.startIndex, to: range.lowerBound)
            segments.append(lower..<(lower + text[range].count))
        }
        let characters = Array(text)
        func isCJKSegment(_ index: Int) -> Bool { segments[index].allSatisfy { isCJK(characters[$0]) } }
        let touching = segments.indices.filter { segments[$0].overlaps(changed) }
        guard var first = touching.first, var last = touching.last else { return nil }
        while first > 0, segments[first - 1].count == 1, isCJKSegment(first - 1),
              segments[first - 1].upperBound == segments[first].lowerBound { first -= 1 }
        while last + 1 < segments.count, segments[last + 1].count == 1, isCJKSegment(last + 1),
              segments[last].upperBound == segments[last + 1].lowerBound { last += 1 }
        var span = segments[first].lowerBound..<segments[last].upperBound
        if span.count < 2 {
            if first > 0, isCJKSegment(first - 1), segments[first - 1].count <= 3,
               segments[first - 1].upperBound == span.lowerBound {
                span = segments[first - 1].lowerBound..<span.upperBound
            } else if last + 1 < segments.count, isCJKSegment(last + 1), segments[last + 1].count <= 3,
                      span.upperBound == segments[last + 1].lowerBound {
                span = span.lowerBound..<segments[last + 1].upperBound
            }
        }
        guard span.count >= 2, span.count <= cjkPhraseMax else { return nil }
        return span
    }

    /// Word-form changes (singular/plural, tense) are grammar edits, not mishearings.
    static func isInflection(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard long.hasPrefix(short) else { return false }
        return ["s", "es", "ed", "d", "ing", "er", "est", "'s", "’s"].contains(String(long.dropFirst(short.count)))
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1] ? previous[j - 1] : 1 + min(previous[j - 1], previous[j], current[j - 1])
            }
            previous = current
        }
        return previous[b.count]
    }

    /// Replacing with another common word is a content change, not teaching the dictionary (words of three letters or fewer are already not learned).
    static let commonWords: Set<String> = Set("""
    the and for not with you this but his from they say her she will one all would there their what out about who \
    get which when make can like time just him know take into year your good some could them see other than then now \
    look only come over think also back after use two how our work first well way even new want because any these give \
    day most are was were been has had did does said went made got came took saw knew thought where why here very much \
    many still too again off down never every own same another both each few more less last next while before through \
    under between should might must being have that its yes okay
    """.split(separator: " ").map(String.init))
}

/// Observes the edit the user makes to the pasted text in the target input field after pasting (the input for automatically adding words to the dictionary).
/// The implementation reads the target App's input field and takes only the pasted span; the content never leaves the machine.
public protocol DictationEditSource: Sendable {
    /// Called right after `pastedText` was pasted into the currently focused input field. Returns the final form of this text when the user leaves the field, clears it (mostly by pressing Return to send),
    /// or when time runs out; returns nil if unchanged, unreadable, or the position cannot be pinned down.
    func observeEdits(afterPasting pastedText: String) async -> DictationCorrection?
}
