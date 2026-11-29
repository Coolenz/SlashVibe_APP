import Foundation
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

@Suite
struct CloudSpeechSessionWireTests {
    @Test
    func startFrameUsesCamelCaseFields() throws {
        let request = SpeechSessionRequest(
            model: TestFixtures.Fake.asrModelName,
            sampleRate: 16_000,
            language: "zh",
            hotWords: ["SlashVibe"],
            polish: PolishRequest(provider: TestFixtures.Fake.polishProviderName, model: TestFixtures.Fake.polishModelName)
        )

        let frame = try CloudSpeechSessionStarter.startFrame(for: request)
        let data = try #require(frame.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["type"] as? String == "session.start")
        #expect(object["model"] as? String == TestFixtures.Fake.asrModelName)
        #expect(object["sampleRate"] as? Int == 16_000)
        #expect(object["language"] as? String == "zh")
        #expect(object["hotWords"] as? [String] == ["SlashVibe"])
        // polish is a nested object: the flat polishProvider/polishModel keys are the old protocol shape and must not reappear
        let polish = try #require(object["polish"] as? [String: Any])
        #expect(polish["provider"] as? String == TestFixtures.Fake.polishProviderName)
        #expect(polish["model"] as? String == TestFixtures.Fake.polishModelName)
        #expect(object["polishProvider"] == nil)
        #expect(object["polishModel"] == nil)
        #expect(object["sceneContext"] == nil)
        #expect(object["sample_rate"] == nil)
        #expect(object["hot_words"] == nil)
        #expect(object["polish_provider"] == nil)
        #expect(object["polish_model"] == nil)
    }

    @Test
    func startFrameWithoutPolishOmitsPolishKeyEntirely() throws {
        let request = SpeechSessionRequest(
            model: TestFixtures.Fake.asrModelNameB,
            sampleRate: 48_000,
            language: "en",
            hotWords: []
        )

        let frame = try CloudSpeechSessionStarter.startFrame(for: request)
        let data = try #require(frame.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["type"] as? String == "session.start")
        #expect(object["model"] as? String == TestFixtures.Fake.asrModelNameB)
        #expect(object["sampleRate"] as? Int == 48_000)
        // the whole key must be omitted: on the wire polish is an object, and "polish":false is rejected by server decoding
        #expect(object["polish"] == nil)
        #expect(object["polishProvider"] == nil)
        #expect(object["polishModel"] == nil)
    }

    /// context.polish frame: the outbound type literal
    /// is the only risk point (a typo is a fatal WS_UNKNOWN_TYPE rejection); this locks the frame shape.
    @Test
    func contextPolishFrameUsesRenamedType() throws {
        let context = SceneContextPayload(
            scene: .ai,
            appName: "ChatGPT",
            screenLines: ["Line 0", "Line 1"]
        )
        let frame = try CloudSpeechSessionClient.contextPolishFrame(context)
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any]
        )

        #expect(object["type"] as? String == "context.polish")
        #expect(!frame.contains("context.update"))
        let sceneContext = try #require(object["sceneContext"] as? [String: Any])
        #expect(sceneContext["scene"] as? String == "ai")
        #expect(sceneContext["appName"] as? String == "ChatGPT")
        #expect(sceneContext["screenLines"] as? [String] == ["Line 0", "Line 1"])
        // session-level config is not resent with follow-up frames
        #expect(sceneContext["styleLevel"] == nil)
        #expect(sceneContext["scene_context"] == nil)
        #expect(sceneContext["screen_lines"] == nil)
    }

    /// context.asr outbound frame: the line array is the whole payload; it does not carry scene/appName (already in the opening snapshot).
    @Test
    func asrContextFrameCarriesLinesOnly() throws {
        let frame = try CloudSpeechSessionClient.asrContextFrame(["dev environment", "Alloy logs"])
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any]
        )

        #expect(object["type"] as? String == "context.asr")
        #expect(object["lines"] as? [String] == ["dev environment", "Alloy logs"])
        #expect(object["sceneContext"] == nil)
        #expect(object["scene"] == nil)
    }

    @Test
    func decodeCamelCaseServerEvents() {
        // opened.sessionId is kept: the client persists it into DictationRecord for cross-side correlation (grep server logs).
        // opened.model is still trimmed (the echo is redundant).
        #expect(CloudSpeechSessionClient.decode(#"{"type":"opened","sessionId":"s-123","model":"\#(TestFixtures.Fake.asrModelName)"}"#) == .opened(sessionID: "s-123"))
        #expect(CloudSpeechSessionClient.decode(#"{"type":"opened","model":"m"}"#) == .opened(sessionID: nil))
        #expect(CloudSpeechSessionClient.decode(#"{"type":"speechStarted"}"#) == .speechStarted)
        #expect(CloudSpeechSessionClient.decode(#"{"type":"final","text":"hello","model":"m"}"#) == .final(text: "hello", secondPass: nil))
        #expect(CloudSpeechSessionClient.decode(#"{"type":"utteranceEnded"}"#) == .utteranceEnded)
        #expect(CloudSpeechSessionClient.decode(#"{"type":"polishDone","original":"hello","polished":"Hello there","changed":false,"status":"ok"}"#) == .polishDone(polished: "Hello there", changed: false, status: .ok, errorCode: nil))
        #expect(CloudSpeechSessionClient.decode(#"{"type":"polishDone","original":"hello","polished":"hello","changed":false,"status":"failed"}"#) == .polishDone(polished: "hello", changed: false, status: .failed, errorCode: nil))
        // status is a mandatory protocol field: missing (old server shape) or unknown value = contract violation -> internal error ends the session, no silent fallback
        #expect(CloudSpeechSessionClient.decode(#"{"type":"polishDone","original":"hello","polished":"Hello there","changed":true}"#) == .error(code: "internal", message: "polishDone missing or unknown status", fatal: true))
        #expect(CloudSpeechSessionClient.decode(#"{"type":"polishDone","original":"hello","polished":"Hello there","changed":true,"status":"weird"}"#) == .error(code: "internal", message: "polishDone missing or unknown status", fatal: true))
        #expect(CloudSpeechSessionClient.decode(#"{"type":"closed"}"#) == .closed)
    }

    /// DEBUG trace (final.secondPassTrace / polishDone.contextTrace)
    /// not decoded: silently ignored when the server sends it, the event still decodes to the production payload; deep observation goes through the server-side
    /// sessionId log chain. Locked: the client event shape must not change because a trace key appears.
    @Test
    func decodeIgnoresDebugTraceBlocks() {
        #expect(CloudSpeechSessionClient.decode(
            #"{"type":"final","text":"hello","secondPass":"used","secondPassTrace":{"firstPass":"f","secondPass":"s","e1Killed":true}}"#
        ) == .final(text: "hello", secondPass: "used"))
        #expect(CloudSpeechSessionClient.decode(
            #"{"type":"polishDone","polished":"hello","changed":true,"status":"ok","contextTrace":{"scene":"ai","edits":[{"from":"a","to":"b","kept":true}]}}"#
        ) == .polishDone(polished: "hello", changed: true, status: .ok, errorCode: nil))
    }

    /// polishDone.errorCode failure reason code is passed through (defaults to nil when status=ok).
    @Test
    func decodePolishDoneErrorCode() {
        #expect(CloudSpeechSessionClient.decode(
            #"{"type":"polishDone","polished":"original","changed":false,"status":"failed","errorCode":"finalize_fallback"}"#
        ) == .polishDone(polished: "original", changed: false, status: .failed, errorCode: "finalize_fallback"))
        #expect(CloudSpeechSessionClient.decode(
            #"{"type":"polishDone","polished":"original","changed":false,"status":"failed","errorCode":"upstream"}"#
        ) == .polishDone(polished: "original", changed: false, status: .failed, errorCode: "upstream"))
    }
}
