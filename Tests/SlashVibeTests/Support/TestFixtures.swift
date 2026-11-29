import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure

enum TestFixtures {
    static let httpOrigin = "http://127.0.0.1:8889"

    static let capabilitiesURL = BackendEndpointConfiguration.Speech.capabilitiesURL(from: httpOrigin)
    static let sceneRulesURL = BackendEndpointConfiguration.Speech.sceneRulesURL(from: httpOrigin)
    static let asrWebSocketURL = BackendEndpointConfiguration.Speech.websocketURL(fromHTTPOrigin: httpOrigin)
    static let authBaseURL = "https://auth.example.test/v1/auth"
    static let userBaseURL = "https://user.example.test/v1/user"
    /// Token allowlist of the test backend host: the example.test address above and the loopback address of `httpOrigin`.
    static let recipientPolicy = TokenRecipientPolicy(allowedDomains: ["example.test"], allowsLoopback: true)

    /// Fake-name constants: deliberately decoupled from the real backend provider/model lineup.
    /// Tests only care about the **shape/structure** of caps (field mapping, limit values, wire encoding) and do not pin real provider names;
    /// when the backend adds/removes/renames models these constants need no sync. Change them only when the caps **shape** changes.
    enum Fake {
        static let asrProviderName = "asr-alpha"
        static let asrModelName = "alpha-rt"
        /// Second ASR provider/model group: for scenarios that need multiple providers such as "non-default but validly selected" and "different provider caps".
        static let asrProviderNameB = "asr-bravo"
        static let asrModelNameB = "bravo-rt"
        static let polishProviderName = "polish-beta"
        static let polishModelName = "beta-1"
        static let polishModelNameB = "beta-2"
    }

    /// Default capabilities: single ASR provider + single polish provider + scene keys + 7-dimension timeouts.
    /// The builder only checks whether `polishScenes` is non-empty (not its members); non-empty by default means "the server configured scene templates".
    /// The concrete scene vocabulary follows the server broadcast; this fixture does not mirror it -- avoiding worthless sync churn as the vocabulary evolves.
    /// `polishScenes: []` simulates the server having no scene templates configured (scene polishing unavailable).
    /// `polishStyleLevels` defaults to nil = the server has no style levels configured (the client treats it as formal level only).
    static func speechCapabilities(
        polishScenes: [String] = ["other"],
        polishStyleLevels: [String: [StyleLevel]]? = nil,
        timeouts: SpeechTimeouts = TestFixtures.defaultTimeouts
    ) -> SpeechCapabilities {
        SpeechCapabilities(
            asrProviders: [
                ASRProviderCapability(
                    name: Fake.asrProviderName,
                    models: [Fake.asrModelName],
                    languages: ["zh", "en"],
                    maxHotWords: 100,
                    maxHotWordItemChars: 30,
                    maxHotWordChars: 10_000,
                    sampleRates: [16_000, 48_000, 44_100],
                    maxSessionSeconds: 300
                )
            ],
            polishProviders: [
                PolishProviderCapability(name: Fake.polishProviderName, models: [Fake.polishModelName])
            ],
            polishScenes: polishScenes,
            polishStyleLevels: polishStyleLevels,
            timeouts: timeouts
        )
    }

    static var defaultTimeouts: SpeechTimeouts {
        SpeechTimeouts(
            handshake: .seconds(10),
            firstAudio: .seconds(10),
            audioIdle: .seconds(8),
            noSpeech: .seconds(10),
            maxSession: .seconds(300),
            finalizeSettle: .seconds(15),
            polish: .seconds(30)
        )
    }
}
