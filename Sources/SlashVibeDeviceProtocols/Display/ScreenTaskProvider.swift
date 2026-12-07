/// Screen V6 task field 1, defined by `slashvibe_provider_t` in Screen firmware.
/// Token metrics use their own provider codes.
public enum ScreenTaskProvider: UInt8, Sendable, Codable {
    case unknown = 0
    case claudeCode = 1
    case codexCLI = 2
    case geminiCLI = 3
    case cursorAgent = 4
    case codexApp = 5
    case antigravity = 6
    case claude = 7
    case cline = 8
    case codeBuddy = 9
    case devin = 10
    case dsh = 11
    case gitHubCopilot = 12
    case grokBot = 13
    case hermesAgent = 14
    case junie = 15
    case kiloCode = 16
    case kimiCode = 17
    case kiro = 18
    case openClaw = 19
    case openCode = 20
    case openHands = 21
    case piAgent = 22
    case qoder = 23
    case qwenCode = 24
    case rooCode = 25
    case trae = 26
    case windsurf = 27
}
