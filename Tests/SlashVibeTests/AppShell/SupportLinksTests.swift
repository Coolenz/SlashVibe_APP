import Foundation
import Testing
@testable import SlashVibeApp

@Suite struct SupportLinksTests {
    /// The support entries of the help menu and the account menu point to the same set of available channels.
    @Test func supportDestinationsReachTheSharedChannels() {
        #expect(SupportLinks.discord.absoluteString == "https://discord.com/invite/VXBQ4wPphY")
        #expect(SupportLinks.mailto.scheme == "mailto")
        #expect(SupportLinks.mailto.absoluteString == "mailto:" + SupportLinks.email)
        let compose = URLComponents(url: SupportLinks.gmailCompose, resolvingAgainstBaseURL: false)
        #expect(compose?.queryItems?.first(where: { $0.name == "to" })?.value == SupportLinks.email)
        #expect(SupportLinks.privacy.scheme == "https")
    }
}
