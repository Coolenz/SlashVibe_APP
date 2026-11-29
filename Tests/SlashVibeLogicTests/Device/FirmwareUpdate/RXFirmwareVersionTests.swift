import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct RXFirmwareVersionTests {
    /// Packed round-trip truth pair: the revision/revision_string of the AC710RX firmware manifest come from the same data
    @Test(arguments: [("1.0.0.37", 16777253), ("1.0.0.38", 16777254)])
    func stringAndPackedAreInterchangeable(version: String, packed: UInt32) throws {
        let fromString = try #require(RXFirmwareVersion(string: version))
        #expect(fromString.packed == packed)
        let fromPacked = try #require(RXFirmwareVersion(packed: packed))
        #expect(fromPacked.text == version)
    }

    @Test(arguments: [("1.0.0.38", "1.0.0.37"), ("1.1.0.0", "1.0.255.255")])
    func comparesPerSegment(newer: String, older: String) throws {
        let lhs = try #require(RXFirmwareVersion(string: newer))
        let rhs = try #require(RXFirmwareVersion(string: older))
        #expect(lhs > rhs)
    }

    @Test(arguments: ["1.0.0", "1.0.0.256", "1.0.x.37"])
    func rejectsMalformedVersions(version: String) {
        #expect(RXFirmwareVersion(string: version) == nil)
    }
}
