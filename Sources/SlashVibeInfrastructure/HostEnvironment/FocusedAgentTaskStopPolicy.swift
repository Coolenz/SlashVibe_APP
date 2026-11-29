import Foundation

internal enum FocusedAgentTaskStopPolicy {
    static func escapePressCount(
        bundleIdentifier: String,
        isTextInput: Bool,
        contextURL: String? = nil,
        contextTitle: String? = nil
    ) -> Int? {
        guard isTextInput else { return nil }
        if bundleIdentifier == "com.openai.codex" { return 2 }
        guard bundleIdentifier == "com.anthropic.claudefordesktop",
              let contextURL, let url = URL(string: contextURL),
              url.scheme == "app", url.host == "localhost",
              url.path.hasPrefix("/epitaxy/"), url.path.count > "/epitaxy/".count,
              let contextTitle, contextTitle.hasSuffix(" - Claude Code") else { return nil }
        // Claude Desktop Code documents Escape as Stop: https://code.claude.com/docs/en/desktop#keyboard-shortcuts
        return 1
    }
}
