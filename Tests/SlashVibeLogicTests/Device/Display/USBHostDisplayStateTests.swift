import Foundation
import Testing
import SlashVibeDeviceProtocols

@Suite
struct USBHostDisplayStateTests {
    @Test
    func fixedUpstreamPayloadsRoundTrip() throws {
        struct Vector: Decodable { let name: String; let payload: String }
        let fixture = DeviceProtocolFixturePaths.url(named: "host-display-state-v1-vectors.json")
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: fixture))
        #expect(vectors.count == 2)
        for vector in vectors {
            let bytes = CDCHex.data(vector.payload)
            let payload = try USBHostDisplayStatePayload.decode(bytes)
            #expect(payload.state == (vector.name == "asleep" ? .asleep : .awake))
            #expect(payload.encoded() == bytes)
        }
    }

    @Test
    func rejectsAmbiguousHostStates() throws {
        #expect(throws: USBHostDisplayStateError.invalidLength) {
            try USBHostDisplayStatePayload.decode(Data([1, 0, 0]))
        }
        for bytes: [UInt8] in [[2, 0, 0, 0], [1, 2, 0, 0], [1, 0, 1, 0], [1, 0, 0, 1]] {
            #expect(throws: USBHostDisplayStateError.invalidFields) {
                try USBHostDisplayStatePayload.decode(Data(bytes))
            }
        }
    }
}
