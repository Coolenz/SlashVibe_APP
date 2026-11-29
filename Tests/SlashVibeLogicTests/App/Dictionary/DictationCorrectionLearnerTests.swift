import Testing
@testable import SlashVibeDomain

@Suite
struct DictationCorrectionLearnerTests {
    struct Row: Sendable {
        let original: String
        let corrected: String
        let expected: [String]
    }

    private func learn(_ original: String, _ corrected: String,
                       existing: [String] = [], rejected: [String] = []) -> [String] {
        DictationCorrectionLearner.learnedWords(
            from: DictationCorrection(original: original, corrected: corrected),
            existingKeys: Set(existing.map(UserDictionaryWord.duplicateKey)),
            rejectedKeys: Set(rejected.map(UserDictionaryWord.duplicateKey)))
    }

    /// Learning matrix: a misheard English name, brand capitalization / joined words, Chinese terms (including single-character fixes inside names).
    @Test(arguments: [
        Row(original: "Please send the deck to Shunade by Friday",
            corrected: "Please send the deck to Sinead by Friday", expected: ["Sinead"]),
        Row(original: "I use github every day", corrected: "I use GitHub every day", expected: ["GitHub"]),
        Row(original: "try open whisper tonight", corrected: "try OpenWhispr tonight", expected: ["OpenWhispr"]),
        // Chinese dictation samples (original vs. corrected text) written as Unicode escapes.
        Row(original: "\u{628A}\u{8FD9}\u{4E2A}\u{4EA4}\u{7ED9}\u{6597}\u{5B9D}\u{5904}\u{7406}", corrected: "\u{628A}\u{8FD9}\u{4E2A}\u{4EA4}\u{7ED9}\u{8C46}\u{5305}\u{5904}\u{7406}", expected: ["\u{8C46}\u{5305}"]),
        Row(original: "\u{4ECA}\u{5929}\u{548C}\u{5F20}\u{4E09}\u{4E30}\u{5F00}\u{4F1A}\u{FF0C}", corrected: "\u{4ECA}\u{5929}\u{548C}\u{5F20}\u{4E09}\u{5CF0}\u{5F00}\u{4F1A}\u{FF0C}", expected: ["\u{5F20}\u{4E09}\u{5CF0}"]),
        Row(original: "\u{8BF7}\u{8054}\u{7CFB}\u{674E}\u{857E}\u{786E}\u{8BA4}", corrected: "\u{8BF7}\u{8054}\u{7CFB}\u{674E}\u{96F7}\u{786E}\u{8BA4}", expected: ["\u{674E}\u{96F7}"]),
        Row(original: "\u{7528} cloud code \u{6539}\u{4E00}\u{4E0B}", corrected: "\u{7528} Claude Code \u{6539}\u{4E00}\u{4E0B}", expected: ["Claude Code"]),
    ])
    func learnsWordsFromCorrections(_ row: Row) {
        #expect(learn(row.original, row.corrected) == row.expected)
    }

    @Test func ignoresRewritesCommonWordsShortWordsAndInflections() {
        #expect(learn("we should meet tomorrow morning", "let us cancel everything instead").isEmpty, "rewrite")
        #expect(learn("why did it break", "what did it break").isEmpty, "common word swap")
        #expect(learn("the cat sat", "the dog sat").isEmpty, "short word")
        #expect(learn("run the test again", "run the tests again").isEmpty, "inflection")
        #expect(learn("send it to the team", "send it to the platform").isEmpty, "unrelated word")
        #expect(learn("hello, world", "hello world").isEmpty, "punctuation only")
        #expect(learn("add more", "add more text here").isEmpty, "pure insertion is not a correction")
    }

    @Test func skipsWordsAlreadyKnownOrRejectedAndCapsTheBatch() {
        #expect(learn("ask Shunade", "ask Sinead", existing: ["sinead"]).isEmpty)
        #expect(learn("ask Shunade", "ask Sinead", rejected: ["Sinead"]).isEmpty)
        let many = learn("Shunade Kubernets Postgress Terraformm and Graphanna are here today with everyone else and more people",
                         "Sinead Kubernetes Postgres Terraform and Grafana are here today with everyone else and more people")
        #expect(many.count == DictationCorrectionLearner.maxWordsPerCorrection)
    }
}
