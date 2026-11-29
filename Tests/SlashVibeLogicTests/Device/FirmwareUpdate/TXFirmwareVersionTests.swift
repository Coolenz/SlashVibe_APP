import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct TXFirmwareVersionTests {
    /// Pack/unpack round-trip truth pair: the AC710TX firmware manifest's revision/revision_string come from the same source data
    @Test(arguments: [("1.1.0.108", 16842860), ("1.0.0.37", 16777253), ("1.1.0.107", 16842859)])
    func stringAndPackedAreInterchangeable(version: String, packed: UInt32) throws {
        let fromString = try #require(TXFirmwareVersion(string: version))
        #expect(fromString.packed == packed)
        let fromPacked = try #require(TXFirmwareVersion(packed: packed))
        #expect(fromPacked.text == version)
    }

    @Test(arguments: [("1.1.0.108", "1.1.0.107"), ("1.2.0.0", "1.1.255.255"), ("1.1.1.0", "1.1.0.255")])
    func comparesPerSegmentWhichEqualsPackedOrder(newer: String, older: String) throws {
        let lhs = try #require(TXFirmwareVersion(string: newer))
        let rhs = try #require(TXFirmwareVersion(string: older))
        #expect(lhs > rhs)
        #expect(lhs.packed > rhs.packed)
    }

    @Test(arguments: ["", "1.1.0", "1.1.0.256", "1.1.x.108", "1.1.0.108.1"])
    func rejectsMalformedVersions(version: String) {
        #expect(TXFirmwareVersion(string: version) == nil)
    }
}
