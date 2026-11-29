import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for control messages: request encoding, decoding of replies and events, body size limit.
@Suite
struct USBControlMessageTests {
    struct Vector: Decodable {
        let name: String
        let payloadHex: String
        let wireHex: String
    }

    @Test
    func batteryReadRequestIsByteIdenticalToTheSharedVector() throws {
        let data = try Data(contentsOf: DeviceProtocolFixturePaths.url(named: "usb-pw-hdlc-v1-vectors.json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let vectors = try decoder.decode([Vector].self, from: data)
        let vector = try #require(vectors.first { $0.name == "ctl1_read_battery" })

        let request = try USBControlMessageRequest(id: 7, target: .controller, method: USBTXBatteryControl.read.name)
        #expect(request.body == hex(vector.payloadHex))
        #expect(USBHDLCFrameCodec.encode(USBHDLCFrame(address: .controlMessage, body: request.body)) == hex(vector.wireHex))
    }

    @Test
    func requestsTheDeviceWouldRejectAreRejectedBeforeEncoding() {
        #expect(throws: USBControlMessageError.zeroRequestID) {
            try USBControlMessageRequest(id: 0, target: .screen, method: "sys.protocol.hello")
        }
        #expect(throws: USBControlMessageError.argsNotObject) {
            try USBControlMessageRequest(id: 2, target: .screen, method: "sys.protocol.list", args: .number(1))
        }
        for method in ["status.battery", "a.b.c.d", "Status.battery.read", ".a.b", "a.b.", "a..b", "a._b.c", "a.1b.c", ""] {
            #expect(throws: USBControlMessageError.invalidMethod(method), "\"\(method)\"") {
                try USBControlMessageRequest(id: 2, target: .screen, method: method)
            }
        }
    }

    @Test
    func requestBodyOverTheCapIsRejected() {
        let padded = String(repeating: "x", count: USBControlMessageCodec.maximumBodyLength)
        do {
            _ = try USBControlMessageRequest(
                id: 2, target: .screen, method: "sys.protocol.list", args: .object(["pad": .string(padded)]))
            Issue.record("expected the oversized request to be rejected")
        } catch let error as USBControlMessageError {
            guard case .bodyTooLarge(let count) = error else {
                Issue.record("unexpected error \(error)")
                return
            }
            #expect(count > USBControlMessageCodec.maximumBodyLength)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test
    func decodesOkErrorAndConflictReplies() throws {
        let hello = try USBControlMessageCodec.decode(json(
            #"{"id":1,"target":"ESP32P4","method":"sys.protocol.hello","ok":{"mode":"application","board":"real_v6_boe_3_97_no_small","fw":"0.3.186","max_line":1024,"max_reads":1,"max_actions":1}}"#))
        #expect(hello == .reply(.ok(USBControlMessageResult(
            id: 1, target: .screen, method: "sys.protocol.hello",
            fields: [
                "mode": .string("application"),
                "board": .string("real_v6_boe_3_97_no_small"),
                "fw": .string("0.3.186"),
                "max_line": .number(1024),
                "max_reads": .number(1),
                "max_actions": .number(1),
            ]))))

        let busy = try USBControlMessageCodec.decode(json(
            #"{"id":3,"target":"ESP32P4","method":"display.mode.set","error":{"code":"busy","retryable":true}}"#))
        #expect(busy == .reply(.failure(USBControlMessageFailure(
            id: 3, target: .screen, method: "display.mode.set", code: "busy", retryable: true))))

        let conflict = try USBControlMessageCodec.decode(json(
            #"{"id":4,"target":"ESP32P4","method":"settings.screen.apply","error":{"code":"conflict","retryable":false,"revision":12}}"#))
        #expect(conflict == .reply(.failure(USBControlMessageFailure(
            id: 4, target: .screen, method: "settings.screen.apply", code: "conflict", retryable: false, revision: 12))))
    }

    @Test
    func decodesUnsolicitedEventsAndFrameRejections() throws {
        let battery = try USBControlMessageCodec.decode(json(
            #"{"id":0,"target":"TX","method":"status.battery.changed","seq":3,"event":{"freshness":"fresh","valid":true,"percent":80}}"#))
        #expect(battery == .event(USBControlMessageEvent(
            target: .controller, method: "status.battery.changed", sequence: 3,
            fields: ["freshness": .string("fresh"), "valid": .bool(true), "percent": .number(80)])))

        let rejection = try USBControlMessageCodec.decode(json(
            #"{"id":0,"target":"ESP32P4","method":"sys.frame.reject","error":{"code":"bad_frame","retryable":false}}"#))
        #expect(rejection == .frameRejection(USBControlMessageFrameRejection(code: "bad_frame")))
    }

    @Test
    func rejectsBodiesTheDeviceWouldNeverSend() {
        let oversized = Data(#"{"id":1,"target":"ESP32P4","method":"sys.protocol.hello","ok":{"pad":""#.utf8)
            + Data(String(repeating: "x", count: USBControlMessageCodec.maximumBodyLength).utf8)
            + Data(#""}}"#.utf8)
        let cases: [(String, Data, USBControlMessageError)] = [
            ("ok and error both present", json(#"{"id":1,"target":"ESP32P4","method":"sys.protocol.hello","ok":{},"error":{"code":"x","retryable":false}}"#), .invalidEnvelope),
            ("id is 0 but carries ok", json(#"{"id":0,"target":"ESP32P4","method":"sys.protocol.hello","ok":{}}"#), .invalidEnvelope),
            ("ok is not an object", json(#"{"id":1,"target":"ESP32P4","method":"sys.protocol.hello","ok":"fine"}"#), .invalidEnvelope),
            ("reply carries an event sequence number", json(#"{"id":1,"target":"ESP32P4","method":"sys.protocol.hello","ok":{},"seq":1}"#), .invalidEnvelope),
            ("frame-level reject without error", json(#"{"id":0,"target":"ESP32P4","method":"sys.frame.reject","ok":{}}"#), .invalidEnvelope),
            ("unknown target", json(#"{"id":1,"target":"AW","method":"sys.protocol.hello","ok":{}}"#), .unknownTarget("AW")),
            ("two objects in one frame", json(#"{"id":1,"target":"ESP32P4","method":"sys.protocol.hello","ok":{}}{"id":2}"#), .malformedBody),
            ("not JSON", Data("hello".utf8), .malformedBody),
            ("body exceeds the limit", oversized, .bodyTooLarge(oversized.count)),
        ]
        for (label, body, error) in cases {
            #expect(throws: error, "\(label)") { try USBControlMessageCodec.decode(body) }
        }
    }

    @Test
    func firmwareInspectionRequestsCarryNoArguments() throws {
        for method in [USBControlMethod.otaInspect, USBControlMethod.firmwareRead] {
            let request = try USBControlMessageRequest(id: 3, target: method.target, method: method.name)
            #expect(text(request.body) == #"{"id":3,"target":"ESP32P4","method":"\#(method.name)","args":{}}"#)
        }
    }

    @Test
    func decodesOTAInspectionReplies() throws {
        let reply = try USBControlMessageCodec.decode(json(
            #"{"id":3,"target":"ESP32P4","method":"maint.ota.inspect","ok":{"version":"0.3.186","running":"ota_1","configured":"ota_1","health":"valid","pending_verify":false,"app":"slashvibe_dashboard","recovered":false,"last_invalid":"-"}}"#))
        guard case .reply(.ok(let result)) = reply else {
            Issue.record("expected an ok reply")
            return
        }
        let healthy = try USBOTAInspection(fields: result.fields)
        #expect(healthy.version == "0.3.186")
        #expect(healthy.applicationName == "slashvibe_dashboard")
        #expect(healthy.runningPartition == "ota_1")
        #expect(healthy.configuredPartition == "ota_1")
        #expect(healthy.health == "valid")
        #expect(!healthy.pendingVerify)
        #expect(!healthy.recovered)
        #expect(healthy.lastInvalidPartition == nil)
        #expect(healthy.deviceHealth == ScreenFirmwareDeviceHealth(
            state: "valid", pendingVerify: false, otaActive: nil, recovered: false, lastInvalidPartition: nil))

        let rolledBack = try USBOTAInspection(fields: fields(
            #"{"version":"0.3.187","running":"ota_0","configured":"ota_1","health":"valid","pending_verify":false,"app":"slashvibe_dashboard","recovered":true,"last_invalid":"ota_1"}"#))
        #expect(rolledBack.recovered)
        #expect(rolledBack.lastInvalidPartition == "ota_1")
    }

    @Test
    func decodesFirmwareIdentityReplies() throws {
        let digest = String(repeating: "ab", count: 32)
        let reply = try USBControlMessageCodec.decode(json(
            #"{"id":4,"target":"ESP32P4","method":"diag.firmware.read","ok":{"version":"0.3.186","idf":"v5.5.1","sha256":"\#(digest)"}}"#))
        guard case .reply(.ok(let result)) = reply else {
            Issue.record("expected an ok reply")
            return
        }
        let identity = try USBFirmwareIdentity(fields: result.fields)
        #expect(identity.version == "0.3.186")
        #expect(identity.idf == "v5.5.1")
        #expect(identity.elfSHA256 == digest)
    }

    @Test(arguments: [
        ("partition name missing", #"{"version":"0.3.186","configured":"ota_1","health":"valid","pending_verify":false,"app":"a","recovered":false,"last_invalid":"-"}"#),
        ("boolean written as a string", #"{"version":"1","running":"ota_1","configured":"ota_1","health":"valid","pending_verify":"false","app":"a","recovered":false,"last_invalid":"-"}"#),
        ("app name is empty", #"{"version":"1","running":"ota_1","configured":"ota_1","health":"valid","pending_verify":false,"app":"","recovered":false,"last_invalid":"-"}"#),
    ])
    func rejectsOTAInspectionRepliesOutsideTheContract(_ label: String, ok: String) {
        #expect(throws: USBFirmwareInspectionError.malformed, "\(label)") {
            try USBOTAInspection(fields: fields(ok))
        }
    }

    @Test(arguments: [
        ("digest in uppercase", "AB"),
        ("digest has the wrong length", "abc"),
    ])
    func rejectsFirmwareIdentityRepliesWithMalformedDigests(_ label: String, digest: String) {
        let ok = #"{"version":"1","idf":"v5.5.1","sha256":"\#(digest)"}"#
        #expect(throws: USBFirmwareInspectionError.malformed, "\(label)") {
            try USBFirmwareIdentity(fields: fields(ok))
        }
    }

    private func fields(_ ok: String) throws -> [String: PluginLinkJSON] {
        try JSONDecoder().decode([String: PluginLinkJSON].self, from: Data(ok.utf8))
    }

    private func json(_ text: String) -> Data {
        Data(text.utf8)
    }

    private func text(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    private func hex(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map {
            UInt8(text.dropFirst($0).prefix(2), radix: 16)!
        })
    }
}
