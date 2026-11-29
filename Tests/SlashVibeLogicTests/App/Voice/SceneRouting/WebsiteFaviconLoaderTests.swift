import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite
struct WebsiteFaviconLoaderTests {
    @Test func requestsOnlyTheHostIcon() {
        #expect(WebsiteFaviconLoader.iconURL(host: "docs.example.com")?.absoluteString == "https://docs.example.com/favicon.ico")
    }

    @Test func rejectsPathsCredentialsQueriesAndPorts() {
        for host in ["example.com/path", "user@example.com", "example.com?q=1", "example.com#fragment", "example.com:443", "not a host"] {
            #expect(WebsiteFaviconLoader.iconURL(host: host) == nil)
        }
    }
}
