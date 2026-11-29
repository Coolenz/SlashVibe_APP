import Foundation
import Testing
@testable import SlashVibeInfrastructure

/// `codesign -d` detail output goes to stderr and stdout is empty; the stream-routing contract for TeamID extraction is pinned here,
/// and the fed shape is taken from real codesign -d --verbose=4 output.
@Suite
struct AppPackageInstallerTeamIDTests {

    private let displayOutput = """
        Executable=/Applications/SlashVibe.app/Contents/MacOS/SlashVibe
        Identifier=com.slashvibe.desktop
        Format=app bundle with Mach-O universal (x86_64 arm64)
        CodeDirectory v=2050 size=1234 flags=0x10000(runtime) hashes=20+67
        Authority=Developer ID Application: Example Labs(Shanghai)Technology Co., Ltd. (ABCDE12345)
        Authority=Developer ID Certification Authority
        Authority=Apple Root CA
        TeamIdentifier=ABCDE12345
        """

    @Test
    func extractsTeamIDFromStderrRoute() {
        let display = (status: Int32(0), stdout: Data(), stderr: Data(displayOutput.utf8))
        #expect(AppPackageInstaller.teamID(fromCodesignDisplay: display) == "ABCDE12345")
    }

    /// When the TeamIdentifier line is missing, fall back to the Authority= parenthesized value; the parentheses in the company name (Shanghai)
    /// are not 10 uppercase alphanumeric characters, so they cannot trip the fallback branch.
    @Test
    func authorityFallbackSkipsParenthesizedName() {
        let authorityOnly = """
            Authority=Developer ID Application: Example Labs(Shanghai)Technology Co., Ltd. (ABCDE12345)
            Authority=Developer ID Certification Authority
            """
        let display = (status: Int32(0), stdout: Data(), stderr: Data(authorityOnly.utf8))
        #expect(AppPackageInstaller.teamID(fromCodesignDisplay: display) == "ABCDE12345")
    }

}
