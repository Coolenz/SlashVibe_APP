import SlashVibeDomain

/// Platform identity for the application a jump anchor will activate.
/// Keeping this map in Infrastructure prevents bundle identifiers from leaking
/// into the Domain/Application layers and gives jump/restore one source of truth.
enum JumpAnchorDestination {
    static func bundleIdentifiers(for anchor: JumpAnchor) -> Set<String> {
        switch anchor {
        case .terminal(let terminal):
            let host: TerminalHost = switch terminal {
            case .application(let host), .tmuxPane(let host, _), .openCodeSession(let host, _): host
            case .iTermSession, .iTermSessionByTty: .iTerm
            case .appleTerminalTab: .appleTerminal
            }
            return [bundleIdentifier(for: host)]
        case .application(let application):
            let host: ApplicationHost = switch application {
            case .application(let host): host
            case .codexThread: .codexApp
            case .visualStudioCodeWindow: .visualStudioCode
            case .claudeDesktopSession: .claudeDesktop
            case .grokBot: .grokBot
            }
            return [bundleIdentifier(for: host)]
        }
    }

    static func bundleIdentifier(for host: TerminalHost) -> String {
        switch host {
        case .appleTerminal: "com.apple.Terminal"
        case .iTerm: "com.googlecode.iterm2"
        case .ghostty: "com.mitchellh.ghostty"
        case .warp: "dev.warp.Warp-Stable"
        case .wezTerm: "com.github.wez.wezterm"
        }
    }

    static func bundleIdentifier(for host: ApplicationHost) -> String {
        switch host {
        case .claudeDesktop: "com.anthropic.claudefordesktop"
        case .codexApp: "com.openai.codex"
        case .visualStudioCode: "com.microsoft.VSCode"
        case .grokBot: GrokBotJumpLink.bundleIdentifier
        }
    }
}
