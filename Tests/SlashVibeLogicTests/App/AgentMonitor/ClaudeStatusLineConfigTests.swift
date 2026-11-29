import Foundation
import SlashVibeInfrastructure
import Testing

@Suite struct ClaudeStatusLineConfigTests {
    private let relay = "/tmp/User's Support/hook-relay"
    private let socket = "/tmp/claude-quota.sock"

    @Test func installIsIdempotentAndUninstallRestoresThirdPartyConfiguration() throws {
        let original = Data("""
        {"env":{"EXAMPLE":"preserved"},"statusLine":{"type":"command",
        "command":"printf '%s' \\\"$HOME\\\"; cat # third-party-statusline","padding":2,"refreshInterval":5}}
        """.utf8)
        let installed = try install(original)
        #expect(try install(installed) == installed)
        #expect(ClaudeStatusLineConfig.isInstalled(existingData: installed, relayPath: relay, socketPath: socket))
        let installedRoot = try root(installed)
        let status = try #require(installedRoot["statusLine"] as? [String: Any])
        #expect(status["padding"] as? Int == 2)
        #expect(status["refreshInterval"] as? Int == 5)
        let restored = try #require(try ClaudeStatusLineConfig.uninstall(existingData: installed))
        #expect(try NSDictionary(dictionary: root(restored)).isEqual(to: root(original)))
    }

    @Test func noOriginalStatusLineIsRemovedOnUninstall() throws {
        let installed = try install(nil)
        #expect(try ClaudeStatusLineConfig.uninstall(existingData: installed) == nil)
    }

    @Test func staleRelayPathIsRepairedWithoutNesting() throws {
        let original = Data("{\"statusLine\":{\"type\":\"command\",\"command\":\"cat\"}}".utf8)
        let old = try ClaudeStatusLineConfig.install(existingData: original, relayPath: "/old", socketPath: "/old.sock")
        #expect(!ClaudeStatusLineConfig.isInstalled(existingData: old, relayPath: relay, socketPath: socket))
        let repaired = try install(old)
        let restored = try #require(try ClaudeStatusLineConfig.uninstall(existingData: repaired))
        #expect(try NSDictionary(dictionary: root(restored)).isEqual(to: root(original)))
    }

    @Test func userReplacementIsPreservedOnUninstall() throws {
        var changed = try root(install(nil))
        changed["statusLine"] = ["type": "command", "command": "my-new-statusline"]
        let data = try JSONSerialization.data(withJSONObject: changed)
        #expect(try ClaudeStatusLineConfig.uninstall(existingData: data) == data)
    }

    @Test(arguments: ["broken", "[]", "{\"statusLine\":\"unexpected\"}", "{\"statusLine\":{\"type\":\"future\"}}"])
    func unsupportedConfigurationIsNotOverwritten(json: String) {
        #expect(throws: (any Error).self) { try install(Data(json.utf8)) }
    }

    private func install(_ data: Data?) throws -> Data {
        try ClaudeStatusLineConfig.install(existingData: data, relayPath: relay, socketPath: socket)
    }

    private func root(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
