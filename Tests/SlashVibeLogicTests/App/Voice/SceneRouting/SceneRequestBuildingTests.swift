import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Request assembly and on-the-wire serialization of the scene context (builder attachment rules + start frame JSON shape).
@Suite
struct SceneRequestBuildingTests {
    struct AttachRow: Sendable {
        let polishEnabled: Bool
        let serverHasSceneTemplates: Bool
        let sceneAwarenessEnabled: Bool
        let expectsPolish: Bool
        let expectsSceneContext: Bool
    }

    struct StyleRow: Sendable {
        let scene: Scene
        let style: StyleLevel
        let expected: StyleLevel?
    }

    private var polishSettings: VoiceInputSettings {
        VoiceInputSettings(polishEnabled: true, language: "zh", sampleRate: 16_000)
    }

    private var sceneContext: SceneContextPayload {
        SceneContextPayload(
            scene: .email,
            appName: "Gmail",
            screenLines: ["Nearby"]
        )
    }

    /// Attachment matrix: no polish / server has no scene template / scene awareness off — none send sceneContext.
    @Test(arguments: [
        AttachRow(polishEnabled: true, serverHasSceneTemplates: true, sceneAwarenessEnabled: true,
                  expectsPolish: true, expectsSceneContext: true),
        AttachRow(polishEnabled: false, serverHasSceneTemplates: true, sceneAwarenessEnabled: true,
                  expectsPolish: false, expectsSceneContext: false),
        AttachRow(polishEnabled: true, serverHasSceneTemplates: false, sceneAwarenessEnabled: true,
                  expectsPolish: true, expectsSceneContext: false),
        AttachRow(polishEnabled: true, serverHasSceneTemplates: true, sceneAwarenessEnabled: false,
                  expectsPolish: true, expectsSceneContext: false),
    ])
    func builderAttachesSceneContextOnlyWhenPolishingIsUsable(_ row: AttachRow) {
        var settings = VoiceInputSettings(polishEnabled: row.polishEnabled, language: "zh", sampleRate: 16_000)
        settings.scenePolishEnabled = row.sceneAwarenessEnabled
        let caps = row.serverHasSceneTemplates
            ? TestFixtures.speechCapabilities()
            : TestFixtures.speechCapabilities(polishScenes: [])
        let request = SpeechSessionRequestBuilder.makeRequest(
            caps: caps,
            settings: settings,
            hotWords: [],
            sceneContext: sceneContext
        )
        #expect((request.polish != nil) == row.expectsPolish)
        if row.expectsSceneContext {
            #expect(request.sceneContext == sceneContext)
        } else {
            #expect(request.sceneContext == nil)
        }
    }

    @Test
    func startFrameEncodesSceneContextInsidePolish() throws {
        let request = SpeechSessionRequestBuilder.makeRequest(
            caps: TestFixtures.speechCapabilities(),
            settings: polishSettings,
            hotWords: [],
            sceneContext: sceneContext
        )
        let frame = try CloudSpeechSessionStarter.startFrame(for: request)
        let data = try #require(frame.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        // sceneContext is nested inside the polish object; appearing at the top level is the old protocol shape
        let polish = try #require(object["polish"] as? [String: Any])
        let sceneObject = try #require(polish["sceneContext"] as? [String: Any])
        #expect(sceneObject["scene"] as? String == "email")
        #expect(sceneObject["appName"] as? String == "Gmail")
        // screenLines is the only on-the-wire screen field; axContentText is used only locally on the client,
        // the protocol has no textbox field
        #expect(sceneObject["screenLines"] as? [String] == ["Nearby"])
        #expect(sceneObject["axContentText"] == nil)
        #expect(sceneObject["textbox"] == nil)
        #expect(object["sceneContext"] == nil)
    }

    // MARK: - second-pass resource negotiation (asrContextPlanned) and sample rate clamping

    /// start frame shape: asrContextPlanned=true sends a top-level boolean; when false the whole key is omitted
    /// (= the server default "do not wait for lines, do not accumulate audio"). The termExtraction selection key
    /// is not sent (the server falls back to the first term-extraction entry per caps), and no build may contain that key.
    @Test
    func startFrameEncodesAsrContextPlannedAndOmitsTermExtraction() throws {
        let declared = SpeechSessionRequestBuilder.makeRequest(
            caps: TestFixtures.speechCapabilities(),
            settings: polishSettings,
            hotWords: [],
            sceneContext: sceneContext,
            asrContextPlanned: true
        )
        let frame = try CloudSpeechSessionStarter.startFrame(for: declared)
        let data = try #require(frame.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["asrContextPlanned"] as? Bool == true)
        let polish = try #require(object["polish"] as? [String: Any])
        #expect(polish["termExtraction"] == nil)
        #expect(polish["contextTrace"] == nil)
        #expect(object["termExtraction"] == nil)

        let undeclared = SpeechSessionRequestBuilder.makeRequest(
            caps: TestFixtures.speechCapabilities(),
            settings: polishSettings,
            hotWords: []
        )
        let plainFrame = try CloudSpeechSessionStarter.startFrame(for: undeclared)
        let plainData = try #require(plainFrame.data(using: .utf8))
        let plainObject = try #require(JSONSerialization.jsonObject(with: plainData) as? [String: Any])
        #expect(plainObject["asrContextPlanned"] == nil)
    }

    /// Sample rate zero preset: when the locally persisted value is not in caps sampleRates (e.g. a stored 44100 after the backend converged to [16000])
    /// it falls back to the first caps entry — passing it through would get the whole connection rejected by the server with WS_CONFIG_INVALID.
    @Test
    func builderClampsStoredSampleRateToCaps() {
        // Backend converged shape: caps broadcasts only 16000
        let converged = SpeechCapabilities(
            asrProviders: [
                ASRProviderCapability(
                    name: TestFixtures.Fake.asrProviderName,
                    models: [TestFixtures.Fake.asrModelName],
                    languages: [],
                    maxHotWords: 100,
                    maxHotWordItemChars: 30,
                    maxHotWordChars: 10_000,
                    sampleRates: [16_000],
                    maxSessionSeconds: 300
                )
            ],
            polishProviders: [],
            timeouts: TestFixtures.defaultTimeouts
        )
        let clamped = SpeechSessionRequestBuilder.makeRequest(
            caps: converged,
            settings: VoiceInputSettings(polishEnabled: false, language: "zh", sampleRate: 44_100),
            hotWords: []
        )
        #expect(clamped.sampleRate == 16_000)

        let known = SpeechSessionRequestBuilder.makeRequest(
            caps: TestFixtures.speechCapabilities(),
            settings: VoiceInputSettings(polishEnabled: false, language: "zh", sampleRate: 48_000),
            hotWords: []
        )
        #expect(known.sampleRate == 48_000)
    }

    // MARK: - style level (styleLevel) injection

    private var styleCaps: SpeechCapabilities {
        TestFixtures.speechCapabilities(
            polishStyleLevels: [
                "email": [.formal, .casual, .excited, .structured],
                "work-im": [.formal, .casual, .excited, .structured],
                "personal-chat": [.formal, .casual, .verycasual, .structured],
                "ai": [.formal, .structured],
            ]
        )
    }

    /// Tier per scenario: scenarios inside the matrix are injected as usual (structured includes ai), tiers outside the matrix are omitted
    /// (the same rule as the server returning formal).
    @Test(arguments: [
        StyleRow(scene: .workIm, style: .structured, expected: .structured),
        StyleRow(scene: .ai, style: .structured, expected: .structured),
        StyleRow(scene: .email, style: .casual, expected: .casual),
        StyleRow(scene: .personalChat, style: .verycasual, expected: .verycasual),
        StyleRow(scene: .personalChat, style: .excited, expected: nil),
    ])
    func builderInjectsPerSceneStyleOnlyWhereSupported(_ row: StyleRow) {
        var settings = polishSettings
        settings.polishStyleLevelByScene = [row.scene: row.style]
        let payload = SceneContextPayload(
            scene: row.scene,
            appName: row.scene == .workIm ? "Slack" : (row.scene == .ai ? "ChatGPT" : "Messages"),
            screenLines: row.scene == .ai ? ["\u{4EE3}\u{7801}\u{884C}"] : []
        )
        let request = SpeechSessionRequestBuilder.makeRequest(
            caps: styleCaps, settings: settings, hotWords: [], sceneContext: payload
        )
        #expect(request.polish?.styleLevel == row.expected)
    }

}
