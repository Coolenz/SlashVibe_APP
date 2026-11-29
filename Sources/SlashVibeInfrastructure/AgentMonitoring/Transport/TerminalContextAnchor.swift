import Foundation
import SlashVibeDomain

/// Derive a terminal `JumpAnchor` from the hook invocation context.
///
/// CLI providers (Claude Code, Codex) run in a terminal, so the anchor is always a terminal target.
/// A tmux pane takes precedence over precise host-terminal positioning; when the host cannot be recognized, returns nil
/// and no unreliable anchor is constructed. This logic is provider-agnostic and shared by the two CLI adapters.
enum TerminalContextAnchor {
    static func jumpAnchor(from context: HookInvocationContext) -> JumpAnchor? {
        if let tmuxPane = context.tmuxPane, let host = terminalHost(from: context.termProgram) {
            return .terminal(.tmuxPane(host: host, id: tmuxPane))
        }
        if context.termProgram == "Apple_Terminal", let tty = context.tty {
            return .terminal(.appleTerminalTab(tty: tty))
        }
        if context.termProgram == "iTerm.app", let sessionID = context.termSessionId {
            return .terminal(.iTermSession(id: sessionID))
        }
        if let host = terminalHost(from: context.termProgram) {
            return .terminal(.application(host))
        }
        return nil
    }

    static func terminalHost(from termProgram: String?) -> TerminalHost? {
        switch termProgram {
        case "Apple_Terminal":
            return .appleTerminal
        case "iTerm.app":
            return .iTerm
        case "ghostty":
            return .ghostty
        case "WarpTerminal":
            return .warp
        case "WezTerm":
            return .wezTerm
        default:
            return nil
        }
    }
}
