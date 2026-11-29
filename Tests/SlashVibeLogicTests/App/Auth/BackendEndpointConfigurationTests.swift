import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite("BackendEndpointConfiguration")
struct BackendEndpointConfigurationTests {
    enum Endpoint: CaseIterable, Sendable {
        case speechCapabilities
        case speechWebSocket
        case authRefresh

        var expectedURLs: [String] {
            switch self {
            case .speechCapabilities: return ["https://api.example.test/v1/speech/capabilities"]
            case .speechWebSocket: return ["wss://api.example.test/v1/speech/ws"]
            case .authRefresh: return ["https://api.example.test/v1/auth/refresh"]
            }
        }

        func urls(origin: String) -> [URL] {
            switch self {
            case .speechCapabilities:
                return [BackendEndpointConfiguration.Speech.capabilitiesURL(from: origin)]
            case .speechWebSocket:
                return [BackendEndpointConfiguration.Speech.websocketURL(fromHTTPOrigin: origin)]
            case .authRefresh:
                return [BackendEndpointConfiguration.Auth.refreshURL(from: origin)]
            }
        }
    }

    /// Endpoint assembly matrix: path and scheme contracts of voice capabilities/WS and auth refresh.
    @Test(arguments: Endpoint.allCases)
    func endpointsAppendExpectedPaths(_ endpoint: Endpoint) {
        #expect(endpoint.urls(origin: "https://api.example.test").map(\.absoluteString) == endpoint.expectedURLs)
    }

    @Test(arguments: [
        "https://api.example.test",
        "http://localhost:8889",
        "http://127.0.0.1:8890/",
        "http://[::1]:8888",
    ])
    func resolvedOriginUsesExplicitConfiguration(origin: String) throws {
        let resolved = try BackendEndpointConfiguration.resolvedOrigin(
            infoKey: "SlashVibeSpeechOrigin",
            infoDictionary: ["SlashVibeSpeechOrigin": origin]
        )
        #expect(resolved == origin)
    }

    @Test(arguments: [
        "$(SLASHVIBE_SPEECH_ORIGIN)",
        "https://$(BACKEND_HOST)",
        " https://api.example.test",
        "https://api.example.test ",
        "https://",
        "api.example.test",
        "ftp://api.example.test",
        "https://user:password@api.example.test",
        "https://api.example.test/v1",
        "https://api.example.test?env=dev",
        "https://api.example.test#fragment",
        "http://localhost:0",
        "http://localhost:65536",
    ])
    func invalidOriginsFail(origin: String) {
        let key = "SlashVibeSpeechOrigin"
        #expect(throws: BackendEndpointConfiguration.ConfigurationError.invalidOrigin(key)) {
            try BackendEndpointConfiguration.resolvedOrigin(infoKey: key, infoDictionary: [key: origin])
        }
    }

    /// The open-source build switch accepts only YES / NO: a missing or unexpanded build variable is a build contract error.
    @Test
    func buildFlagAcceptsOnlyYesOrNo() throws {
        let key = BackendEndpointConfiguration.softwareUpdateInfoKey
        #expect(try BackendEndpointConfiguration.resolvedFlag(key, infoDictionary: [key: "YES"]))
        #expect(try !BackendEndpointConfiguration.resolvedFlag(key, infoDictionary: [key: "NO"]))
        for invalid: [String: Any] in [[:], [key: "$(SLASHVIBE_SOFTWARE_UPDATE)"], [key: "yes"]] {
            #expect(throws: BackendEndpointConfiguration.ConfigurationError.invalidFlag(key)) {
                try BackendEndpointConfiguration.resolvedFlag(key, infoDictionary: invalid)
            }
        }
    }
}
