import Foundation

/// Single definition of codex CLI install-location candidates — the version gate for hook trust (`CodexHookTrustWriter`)
/// and the quota app-server launch (`CodexAppServerQuotaClient`) share the same list;
/// change only here when the desktop package layout changes.
///
/// Candidate order is priority order: new desktop package layout (since 0.158.x the CLI moved into the `codex-cli/` subdirectory) →
/// old layout × two package names ChatGPT.app / Codex.app (predecessor) → common PATH install locations.
public enum CodexCLILocator {

    public static let executableCandidates: [String] = [
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
        "/Applications/ChatGPT.app/Contents/Resources/codex",
        "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex",
        "/Applications/Codex.app/Contents/Resources/codex",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
    ]

    /// The first candidate that is actually executable; `isExecutableFile` is injected for tests.
    public static func firstExecutableURL(
        isExecutableFile: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        executableCandidates
            .map { URL(fileURLWithPath: $0) }
            .first { isExecutableFile($0.path) }
    }
}
