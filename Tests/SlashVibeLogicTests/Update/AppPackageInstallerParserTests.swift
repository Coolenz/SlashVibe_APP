import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite
struct AppPackageInstallerParserTests {
    private func plistData(_ payload: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: payload, format: .xml, options: 0)
    }

    @Test
    func mountPointPicksFirstNonEmptyEntity() throws {
        let data = try plistData([
            "system-entities": [
                ["cd-registered": true],                              // partition-table entity, no mount point
                ["mount-point": ""],                                  // empty string is common for Apple partitions
                ["mount-point": "/Volumes/SlashVibe 0.3.7"],
            ]
        ])
        #expect(DmgMountPointParser.mountPoint(fromPlist: data)?.path == "/Volumes/SlashVibe 0.3.7")
    }

    @Test
    func teamIDPrefersTeamIdentifierLine() {
        let output = """
            Identifier=com.slashvibe.desktop
            Authority=Developer ID Application: EXAMPLE CO., LTD. (ZZZZZZ1111)
            TeamIdentifier=ABCDE12345
            """
        #expect(CodesignAuthorityParser.teamID(fromVerboseOutput: output) == "ABCDE12345")
    }

    @Test
    func teamIDFallsBackToAuthorityParenthetical() {
        let output = """
            Identifier=com.slashvibe.desktop
            Authority=Apple Development: dev@example.com (ABCDE12345)
            Authority=Apple Worldwide Developer Relations Certification Authority
            """
        #expect(CodesignAuthorityParser.teamID(fromVerboseOutput: output) == "ABCDE12345")
    }

    @Test
    func teamIDRejectsAdHocAndMalformedOutput() {
        #expect(CodesignAuthorityParser.teamID(fromVerboseOutput: "TeamIdentifier=not set") == nil)
        #expect(CodesignAuthorityParser.teamID(fromVerboseOutput: "") == nil)
        #expect(CodesignAuthorityParser.teamID(fromVerboseOutput: "Authority=Developer ID Application: Co (short)") == nil)
    }
}
