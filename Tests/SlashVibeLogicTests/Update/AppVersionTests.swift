import SlashVibeDomain
import Testing

@Suite
struct AppVersionTests {
    @Test(arguments: [("0.3.6", 0, 3, 6), ("1.0.0", 1, 0, 0), ("10.20.30", 10, 20, 30)])
    func parses(version: String, major: Int, minor: Int, patch: Int) throws {
        let parsed = try #require(AppVersion(version))
        #expect(parsed.major == major)
        #expect(parsed.minor == minor)
        #expect(parsed.patch == patch)
        #expect(parsed.description == version)
    }

    @Test(arguments: [("0.3.7", "0.3.6"), ("0.4.0", "0.3.99"), ("1.0.0", "0.999.999")])
    func ordersPerSegment(newer: String, older: String) throws {
        #expect(try #require(AppVersion(newer)) > #require(AppVersion(older)))
    }

    @Test
    func equalVersionsCompareEqual() throws {
        #expect(try AppVersion("0.3.6") == AppVersion("0.3.6"))
    }

    @Test(arguments: ["", "0.3", "0.3.6.1", "0.3.x", "1.0.0-beta"])
    func rejectsMalformed(version: String) {
        #expect(AppVersion(version) == nil)
    }
}
