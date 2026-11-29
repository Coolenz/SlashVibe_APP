import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing

@Suite
struct P4FirmwareVersionTests {
    @Test(arguments: [("0.3.55", 0, 3, 55), ("1.0.0", 1, 0, 0), ("0.0.1", 0, 0, 1)])
    func parsesThreeNumericSegments(version: String, major: UInt16, minor: UInt16, patch: UInt16) throws {
        let parsed = try #require(P4FirmwareVersion(string: version))
        #expect(parsed.major == major)
        #expect(parsed.minor == minor)
        #expect(parsed.patch == patch)
        #expect(parsed.text == version)
    }
    @Test(arguments: [
        ("0.3.56", "0.3.55", true), ("0.4.0", "0.3.99", true), ("1.0.0", "0.999.999", true),
        ("0.3.55", "0.3.55", false),
    ])
    func ordersNumericallyPerSegment(newer: String, older: String, strictlyNewer: Bool) throws {
        let lhs = try #require(P4FirmwareVersion(string: newer))
        let rhs = try #require(P4FirmwareVersion(string: older))
        #expect((lhs > rhs) == strictlyNewer)
        #expect((rhs < lhs) == strictlyNewer)
        if !strictlyNewer {
            #expect(lhs == rhs)
            #expect(!(lhs < rhs) && !(lhs > rhs))
        }
    }

    @Test(arguments: ["", "0.3", "0.3.55.1", "0.3.x", "1.0.0-beta", "0.-1.0", "\u{FF11}.0.0"] /* last: full-width digit one */)
    func rejectsMalformedVersions(version: String) {
        #expect(P4FirmwareVersion(string: version) == nil)
    }
}
