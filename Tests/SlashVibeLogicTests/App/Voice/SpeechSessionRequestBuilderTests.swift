import Foundation
import SlashVibeDomain
import Testing

/// session.start request construction: up-front validation of the hot-word triple limit (count / per-item chars / total chars),
/// aligned with the strict validation of backend caps.SupportsHotWords (exceeding the limit fails the whole session with WS_CONFIG_INVALID).
@Suite
struct SpeechSessionRequestBuilderTests {
    struct Row: Sendable {
        let maxHotWords: Int
        let maxHotWordItemChars: Int
        let maxHotWordChars: Int
        let hotWords: [String]
        let expected: [String]
    }

    private func makeCaps(
        maxHotWords: Int,
        maxHotWordItemChars: Int,
        maxHotWordChars: Int
    ) -> SpeechCapabilities {
        SpeechCapabilities(
            asrProviders: [
                ASRProviderCapability(
                    name: TestFixtures.Fake.asrProviderName,
                    models: [TestFixtures.Fake.asrModelName],
                    languages: [],
                    maxHotWords: maxHotWords,
                    maxHotWordItemChars: maxHotWordItemChars,
                    maxHotWordChars: maxHotWordChars,
                    sampleRates: [16_000],
                    maxSessionSeconds: 300
                )
            ],
            polishProviders: [],
            timeouts: TestFixtures.defaultTimeouts
        )
    }

    private func makeHotWordsRequest(
        caps: SpeechCapabilities,
        hotWords: [String]
    ) -> SpeechSessionRequest {
        SpeechSessionRequestBuilder.makeRequest(
            caps: caps,
            settings: VoiceInputSettings(polishEnabled: false, language: nil, sampleRate: 16_000),
            hotWords: hotWords
        )
    }

    /// Triple-limit matrix: stop appending when the total character count exceeds the limit, unlimited when the total is 0, a single over-limit word only drops that word.
    @Test(arguments: [
        Row(maxHotWords: 10, maxHotWordItemChars: 30, maxHotWordChars: 5,
            hotWords: ["abcd", "efgh", "ij"], expected: ["abcd"]),
        Row(maxHotWords: 10, maxHotWordItemChars: 30, maxHotWordChars: 0,
            hotWords: ["abcd", "efgh", "ijk"], expected: ["abcd", "efgh", "ijk"]),
        Row(maxHotWords: 10, maxHotWordItemChars: 2, maxHotWordChars: 10_000,
            hotWords: ["abc", "de", "fg"], expected: ["de", "fg"]),
    ])
    func hotWordLimitsTruncate(_ row: Row) {
        let request = makeHotWordsRequest(
            caps: makeCaps(
                maxHotWords: row.maxHotWords,
                maxHotWordItemChars: row.maxHotWordItemChars,
                maxHotWordChars: row.maxHotWordChars
            ),
            hotWords: row.hotWords
        )
        #expect(request.hotWords == row.expected)
    }

    /// Character counting is by Unicode scalar (= the server's rune convention): the combining sequence "e" + U+0301 is
    /// 1 grapheme but 2 scalars; the scalar convention catches it, while the grapheme convention would let it through.
    @Test
    func itemCharsCountUnicodeScalarsNotGraphemes() {
        let request = makeHotWordsRequest(
            caps: makeCaps(maxHotWords: 10, maxHotWordItemChars: 1, maxHotWordChars: 0),
            hotWords: ["e\u{0301}"]
        )
        #expect(request.hotWords == [])
    }
}
