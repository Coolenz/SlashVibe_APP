import Foundation
import SlashVibeDomain

/// Claude transcript path derivation: `cwd + cliSessionId` →
/// `~/.claude/projects/<munged-cwd>/<cliSessionId>.jsonl`.
///
/// Claude Code's project directory encoding keeps only ASCII letters and digits, replacing every other character one by one with
/// `-`, including spaces, Chinese characters and path separators. Derivation failure (cwd missing) returns nil — the caller handles it as "this session has no
/// transcript to tail yet" and does not treat it as an error.
enum ClaudeTranscriptLocator {

    /// Registry entry / GUI store entry → transcript file path.
    /// `projectsRoot` defaults to the real `~/.claude/projects`; tests inject a temporary root.
    static func transcriptURL(
        cliSessionID: String,
        cwd: String?,
        projectsRoot: URL = AgentMonitorPaths.claudeProjectsDirectoryURL()
    ) -> URL? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let munged = cwd.replacingOccurrences(of: "[^a-zA-Z0-9]", with: "-", options: .regularExpression)
        return projectsRoot
            .appendingPathComponent(munged)
            .appendingPathComponent("\(cliSessionID).jsonl")
    }

    /// Derivation with an existence check: returns nil when the file is absent (GUI-only session, transcript cleaned up).
    /// The existence check belongs to the read layer (physical IO lives in the owner / locator; consumers do zero IO).
    static func existingTranscriptURL(
        cliSessionID: String,
        cwd: String?,
        projectsRoot: URL = AgentMonitorPaths.claudeProjectsDirectoryURL(),
        fileManager: FileManager = .default
    ) -> URL? {
        guard let url = transcriptURL(cliSessionID: cliSessionID, cwd: cwd, projectsRoot: projectsRoot),
              fileManager.fileExists(atPath: url.path) else { return nil }
        return url
    }
}
