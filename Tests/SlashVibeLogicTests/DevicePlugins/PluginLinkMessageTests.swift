import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing

// Contract pinned: docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md"Message catalog".
// JSON field names and the op catalog are pinned to prevent codec drift; no byte vectors (JSON encoding).
@Suite
struct PluginLinkMessageTests {
    @Test
    func jsonFieldNamesArePinned() throws {
        let helloData = try JSONEncoder().encode(
            PluginLinkMessage.hello(PluginLinkHello(token: "tok-1")))
        let helloJSON = String(decoding: helloData, as: UTF8.self)
        #expect(helloJSON.contains("\"op\":\"hello\""))
        #expect(helloJSON.contains("\"protocolVersion\":1"))
        #expect(helloJSON.contains("\"token\":\"tok-1\""))

        let ackData = try JSONEncoder().encode(PluginLinkMessage.helloAck(PluginLinkHelloAck()))
        #expect(String(decoding: ackData, as: UTF8.self).contains("\"op\":\"helloAck\""))

        let errorData = try JSONEncoder().encode(
            PluginLinkMessage.error(PluginLinkErrorPayload(code: .unsupportedVersion, message: "x")))
        let errorJSON = String(decoding: errorData, as: UTF8.self)
        #expect(errorJSON.contains("\"op\":\"error\""))
        #expect(errorJSON.contains("\"code\":\"unsupportedVersion\""))
        #expect(errorJSON.contains("\"message\":\"x\""))
    }

    @Test
    func protocolVersionIsPinned() {
        #expect(PluginLinkHello.protocolVersion == 1)
    }

    @Test
    func missingOpThrows() {
        #expect(throws: PluginLinkMessageError.missingOp) {
            _ = try JSONDecoder().decode(PluginLinkMessage.self, from: Data(#"{"token":"t"}"#.utf8))
        }
    }

    @Test
    func unknownOpThrows() {
        #expect(throws: PluginLinkMessageError.unknownOp("pixel")) {
            _ = try JSONDecoder().decode(PluginLinkMessage.self, from: Data(#"{"op":"pixel"}"#.utf8))
        }
    }

    @Test
    func malformedPayloadThrows() {
        #expect(throws: PluginLinkMessageError.self) {
            _ = try JSONDecoder().decode(
                PluginLinkMessage.self,
                from: Data(#"{"op":"hello","protocolVersion":"one"}"#.utf8))
        }
        // Non-JSON bytes are rejected by JSONDecoder's pre-parse before reaching init(from:),
        // throwing a native DecodingError; the carrying layer (server glue) maps it uniformly to invalidMessage.
        #expect(throws: (any Error).self) {
            _ = try JSONDecoder().decode(PluginLinkMessage.self, from: Data("not json".utf8))
        }
    }

    @Test
    func displayOpsJsonFieldNamesArePinned() throws {
        let started = try JSONEncoder().encode(PluginLinkMessage.displayStarted(
            PluginLinkDisplayStarted(
                width: 480, height: 800, logicalWidth: 800, logicalHeight: 480,
                format: "jpeg", maxFrameBytes: 524_288, fps: 30)))
        let startedJSON = String(decoding: started, as: UTF8.self)
        #expect(startedJSON.contains("\"op\":\"displayStarted\""))
        #expect(startedJSON.contains("\"width\":480"))
        #expect(startedJSON.contains("\"height\":800"))
        #expect(startedJSON.contains("\"logicalWidth\":800"))
        #expect(startedJSON.contains("\"logicalHeight\":480"))
        #expect(startedJSON.contains("\"format\":\"jpeg\""))
        #expect(startedJSON.contains("\"maxFrameBytes\":524288"))
        #expect(startedJSON.contains("\"fps\":30"))

        let denied = try JSONEncoder().encode(
            PluginLinkMessage.displayStartDenied(PluginLinkDisplayStartDenied(reason: .deviceUnavailable)))
        #expect(String(decoding: denied, as: UTF8.self).contains("\"reason\":\"deviceUnavailable\""))

        let stopped = try JSONEncoder().encode(
            PluginLinkMessage.displayStopped(PluginLinkDisplayStopped(reason: .hostStopping)))
        #expect(String(decoding: stopped, as: UTF8.self).contains("\"reason\":\"hostStopping\""))

        let rejected = try JSONEncoder().encode(
            PluginLinkMessage.displayFrameRejected(PluginLinkDisplayFrameRejected(reason: .sizeMismatch)))
        #expect(String(decoding: rejected, as: UTF8.self).contains("\"reason\":\"sizeMismatch\""))

        let start = try JSONEncoder().encode(
            PluginLinkMessage.displayStart(PluginLinkDisplayStart(fps: 15)))
        #expect(String(decoding: start, as: UTF8.self).contains("\"fps\":15"))

        // The two display ops without payload: only the op on the wire, decoding back to the same message.
        let payloadless: [(PluginLinkMessage, String)] = [
            (.displayAvailable(PluginLinkDisplayAvailable()), #"{"op":"displayAvailable"}"#),
            (.displayStop(PluginLinkDisplayStop()), #"{"op":"displayStop"}"#),
        ]
        for (message, expectedJSON) in payloadless {
            let data = try JSONEncoder().encode(message)
            #expect(String(decoding: data, as: UTF8.self) == expectedJSON)
            #expect(try JSONDecoder().decode(PluginLinkMessage.self, from: data) == message)
        }
    }

    @Test
    func helloAckCapabilitiesArePinnedAndLegacyDecodes() throws {
        let ack = try JSONEncoder().encode(
            PluginLinkMessage.helloAck(PluginLinkHelloAck(capabilities: [PluginLinkHelloAck.capabilityDisplay])))
        let ackJSON = String(decoding: ack, as: UTF8.self)
        #expect(ackJSON.contains("\"op\":\"helloAck\""))
        #expect(ackJSON.contains("\"capabilities\":[\"display\"]"))

        // A helloAck without capabilities: decoding tolerates the omission as an empty set.
        let legacy = try JSONDecoder().decode(PluginLinkMessage.self, from: Data(#"{"op":"helloAck","protocolVersion":1}"#.utf8))
        guard case .helloAck(let payload) = legacy else {
            Issue.record("expected helloAck")
            return
        }
        #expect(payload.capabilities.isEmpty)
    }

    @Test
    func lifecycleOpsRoundTripWithOnlyOpOnTheWire() throws {
        let messages: [PluginLinkMessage] = [
            .ready(PluginLinkReady()),
            .shutdown(PluginLinkShutdown()),
            .ping(PluginLinkPing()),
            .pong(PluginLinkPong()),
        ]
        let expectedJSON = [#"{"op":"ready"}"#, #"{"op":"shutdown"}"#, #"{"op":"ping"}"#, #"{"op":"pong"}"#]
        for (message, json) in zip(messages, expectedJSON) {
            let data = try JSONEncoder().encode(message)
            // Lifecycle messages have no business payload: only the op on the wire.
            #expect(String(decoding: data, as: UTF8.self) == json)
            #expect(try JSONDecoder().decode(PluginLinkMessage.self, from: data) == message)
        }
    }

    @Test
    func binaryOpIsPinned() {
        #expect(PluginLinkBinaryOp.displayFrame == 0x01)
        #expect(PluginLinkBinaryOp.speakerPCM == 0x03)
    }

    @Test
    func joystickStateJsonFieldNamesArePinned() throws {
        let direction = try JSONEncoder().encode(PluginLinkMessage.joystickState(
            PluginLinkJoystickState(
                direction: .left, reset: nil,
                sequence: 7, eventTimeMs: 123_456, generation: 3)))
        let directionJSON = String(decoding: direction, as: UTF8.self)
        #expect(directionJSON.contains("\"op\":\"joystickState\""))
        #expect(directionJSON.contains("\"direction\":\"left\""))
        #expect(directionJSON.contains("\"sequence\":7"))
        #expect(directionJSON.contains("\"eventTimeMs\":123456"))
        #expect(directionJSON.contains("\"generation\":3"))
        // Fields that are not this fact default to absent (missing != false), and do not appear in the JSON.
        #expect(!directionJSON.contains("reset"))

        let reset = try JSONEncoder().encode(PluginLinkMessage.joystickState(
            PluginLinkJoystickState(
                direction: nil, reset: true,
                sequence: 9, eventTimeMs: 1, generation: 2)))
        #expect(String(decoding: reset, as: UTF8.self).contains("\"reset\":true"))
    }

    @Test
    func keyStateJsonFieldNamesArePinned() throws {
        let down = try JSONEncoder().encode(PluginLinkMessage.keyState(
            PluginLinkKeyState(
                key: 2, pressed: true, sequence: 7, eventTimeMs: 123_456, generation: 3)))
        let downJSON = String(decoding: down, as: UTF8.self)
        #expect(downJSON.contains("\"op\":\"keyState\""))
        #expect(downJSON.contains("\"key\":2"))
        #expect(downJSON.contains("\"pressed\":true"))
        #expect(downJSON.contains("\"sequence\":7"))
        #expect(downJSON.contains("\"eventTimeMs\":123456"))
        #expect(downJSON.contains("\"generation\":3"))

        let up = try JSONEncoder().encode(PluginLinkMessage.keyState(
            PluginLinkKeyState(
                key: 1, pressed: false, sequence: 8, eventTimeMs: 1, generation: 1)))
        #expect(String(decoding: up, as: UTF8.self).contains("\"pressed\":false"))
    }

    @Test
    func helloAckInputCapabilityIsPinned() {
        #expect(PluginLinkHelloAck.capabilityInput == "input")
    }

    @Test
    func micOpsJsonFieldNamesArePinned() throws {
        let subscribed = try JSONEncoder().encode(
            PluginLinkMessage.micSubscribed(
                PluginLinkMicSubscribed(format: .linear16Mono16k, source: .deviceMic)))
        let subscribedJSON = String(decoding: subscribed, as: UTF8.self)
        #expect(subscribedJSON.contains("\"op\":\"micSubscribed\""))
        #expect(subscribedJSON.contains("\"sampleRate\":16000"))
        #expect(subscribedJSON.contains("\"channels\":1"))
        #expect(subscribedJSON.contains("\"encoding\":\"linear16\""))
        #expect(subscribedJSON.contains("\"source\":\"deviceMic\""))

        let denied = try JSONEncoder().encode(
            PluginLinkMessage.micSubscribeDenied(PluginLinkMicSubscribeDenied(reason: .permissionDenied)))
        let deniedJSON = String(decoding: denied, as: UTF8.self)
        #expect(deniedJSON.contains("\"op\":\"micSubscribeDenied\""))
        #expect(deniedJSON.contains("\"reason\":\"permissionDenied\""))

        let stopped = try JSONEncoder().encode(
            PluginLinkMessage.micStopped(PluginLinkMicStopped(reason: .interrupted)))
        let stoppedJSON = String(decoding: stopped, as: UTF8.self)
        #expect(stoppedJSON.contains("\"op\":\"micStopped\""))
        #expect(stoppedJSON.contains("\"reason\":\"interrupted\""))

        let subscribe = try JSONEncoder().encode(
            PluginLinkMessage.micSubscribe(PluginLinkMicSubscribe(source: .deviceMic)))
        let subscribeJSON = String(decoding: subscribe, as: UTF8.self)
        #expect(subscribeJSON.contains("\"op\":\"micSubscribe\""))
        #expect(subscribeJSON.contains("\"source\":\"deviceMic\""))
        let unsubscribe = try JSONEncoder().encode(PluginLinkMessage.micUnsubscribe(PluginLinkMicUnsubscribe()))
        #expect(String(decoding: unsubscribe, as: UTF8.self) == #"{"op":"micUnsubscribe"}"#)
    }

    @Test
    func micCapabilityAndBinaryOpArePinned() {
        #expect(PluginLinkHelloAck.capabilityMic == "mic")
        #expect(PluginLinkBinaryOp.micAudioFrame == 0x02)
    }

    @Test
    func speakerCapabilityIsPinned() {
        #expect(PluginLinkHelloAck.capabilitySpeaker == "speaker")
    }

    @Test
    func accessPointEnvironmentIsPinned() {
        let accessPoint = PluginLinkAccessPoint(
            webSocketURL: "ws://127.0.0.1:51000/", token: "tok", configFileURL: "/tmp/a.json")
        #expect(PluginLinkAccessPoint.webSocketURLEnvironmentKey == "SLASHVIBE_PLUGIN_WS_URL")
        #expect(PluginLinkAccessPoint.tokenEnvironmentKey == "SLASHVIBE_PLUGIN_TOKEN")
        #expect(PluginLinkAccessPoint.configFileEnvironmentKey == "SLASHVIBE_PLUGIN_CONFIG")
        #expect(accessPoint.environment == [
            "SLASHVIBE_PLUGIN_WS_URL": "ws://127.0.0.1:51000/",
            "SLASHVIBE_PLUGIN_TOKEN": "tok",
            "SLASHVIBE_PLUGIN_CONFIG": "/tmp/a.json",
        ])
    }
}
