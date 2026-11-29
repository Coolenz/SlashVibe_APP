import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// Jump button: the main window's only icon button `SVIconButton` (the same hover background and disabled translucency).
/// Always holds its place; the icon indicates Terminal / App; disabled when there is no anchor.
struct IslandJumpButton: View {
    let destination: IslandJumpDestination
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        SVIconButton(
            systemImage: systemImage,
            frame: nightScaled(24),
            hitSide: nightScaled(28),
            label: accessibilityLabel,
            isDisabled: destination == .unavailable,
            action: action
        )
    }

    private var systemImage: String {
        switch destination {
        case .terminal: return "terminal"
        case .application: return "macwindow"
        case .unavailable: return "arrow.up.right"
        }
    }
}

extension JumpAnchor {
    var islandJumpAccessibilityLabel: String {
        AppCopy.islandJumpTo(islandJumpHostLabel)
    }

    var islandJumpHostLabel: String {
        switch self {
        case .terminal(let anchor):
            switch anchor {
            case .application(let host):
                return host.islandLabel
            case .iTermSession, .iTermSessionByTty:
                return "iTerm"
            case .appleTerminalTab:
                return "Terminal"
            case .tmuxPane(let host, _):
                return "tmux · \(host.islandLabel)"
            case .openCodeSession(let host, _):
                return "OpenCode · \(host.islandLabel)"
            }
        case .application(let anchor):
            switch anchor {
            case .application(let host):
                return host.islandLabel
            case .codexThread:
                return "Codex.app"
            case .visualStudioCodeWindow:
                return "Visual Studio Code"
            case .claudeDesktopSession:
                return "Claude Desktop"
            case .grokBot:
                return "Grok Bot"
            }
        }
    }
}

extension TerminalHost {
    fileprivate var islandLabel: String {
        switch self {
        case .appleTerminal: return "Terminal"
        case .iTerm: return "iTerm"
        case .ghostty: return "Ghostty"
        case .warp: return "Warp"
        case .wezTerm: return "WezTerm"
        }
    }
}

extension ApplicationHost {
    fileprivate var islandLabel: String {
        switch self {
        case .claudeDesktop: return "Claude Desktop"
        case .codexApp: return "Codex.app"
        case .visualStudioCode: return "Visual Studio Code"
        case .grokBot: return "Grok Bot"
        }
    }
}
