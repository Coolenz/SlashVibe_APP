import Foundation
@testable import SlashVibeInfrastructure
import Testing

/// Claude GUI session-store candidate root discovery (`AgentMonitorPaths.claudeGuiSessionStoreDirectoryURLs`):
/// the userData root forks by subscription form — official login `Claude`, custom-3p `Claude-3p`. The two canonical roots
/// are listed whether or not they exist at launch (the owner silently keeps alive on missing directories, and TTL recovers once the directory appears);
/// existing `Claude`-prefixed directories (dev variants) are appended in name ascending order and deduplicated; non-directories and unrelated prefixes are excluded.
@Suite struct AgentMonitorPathsGUISessionStoreRootsTests {

    private func makeTempAppSupport() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-paths-\(UUID().uuidString.prefix(6))", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test
    func canonicalRootsAndVariantsAreDiscovered() throws {
        // Empty directory: no Claude* directory at all, the two canonical canonical are still listed (machines where Claude is installed later rely on
        // the owner's silent keep-alive to recover).
        let empty = try makeTempAppSupport()
        let canonical = AgentMonitorPaths.claudeGuiSessionStoreDirectoryURLs(
            applicationSupportRoot: empty)
            .map { $0.deletingLastPathComponent().lastPathComponent }
        #expect(canonical == ["Claude", "Claude-3p"])

        // Existing Claude-prefixed directories (dev variant) appended: canonical roots first; variants in ascending byte order by name,
        // with Claude-3p deduplicated against the canonical one of the same name. Files with a Claude prefix are not userData roots and are not listed.
        let populated = try makeTempAppSupport()
        for name in ["Claude-dev", "Claude-3p", "SlashVibe"] {
            try FileManager.default.createDirectory(
                at: populated.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: true)
        }
        try Data().write(to: populated.appendingPathComponent("Claude-config.json"))
        let discovered = AgentMonitorPaths.claudeGuiSessionStoreDirectoryURLs(
            applicationSupportRoot: populated)
            .map { $0.deletingLastPathComponent().lastPathComponent }
        #expect(discovered == ["Claude", "Claude-3p", "Claude-dev"])
    }
}
