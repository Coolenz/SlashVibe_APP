import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for the address 1 device business session: bind and identity body.
@Suite
struct USBDeviceSessionTests {
    @Test
    func bindBodyIsTheTypeByteFollowedByTheLittleEndianSessionID() {
        #expect(USBDeviceSession.bindBody(sessionID: 0x0102_0304_0506_0708) == hex("010807060504030201"))
    }

    @Test
    func identityCarriesTheEchoedSessionAndTheTaskCapacity() throws {
        let identity = try USBDeviceSession.decodeIdentity(hex("02" + "0100000000000000" + "01" + "2A"))
        #expect(identity == USBDeviceSessionIdentity(sessionID: 1, taskCapacity: 42))
    }

    @Test
    func identityRejectsOtherTypesLengthsAndRoles() {
        // Type 0x02, session 1, role 1, capacity 42.
        let valid = hex("02" + "0100000000000000" + "01" + "2A")
        var otherRole = valid
        otherRole[9] = 2
        let cases: [(String, Data, USBDeviceSessionError)] = [
            ("type is bind request", Data([0x01]) + valid.dropFirst(), .unsupportedType(0x01)),
            ("one byte short", valid.dropLast(), .invalidLength(10)),
            ("one byte extra", valid + Data([0]), .invalidLength(12)),
            ("role is not Screen app", otherRole, .unsupportedRole(2)),
        ]
        for (label, body, error) in cases {
            #expect(throws: error, "\(label)") { try USBDeviceSession.decodeIdentity(body) }
        }
    }

    private func hex(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map {
            UInt8(text.dropFirst($0).prefix(2), radix: 16)!
        })
    }
}
