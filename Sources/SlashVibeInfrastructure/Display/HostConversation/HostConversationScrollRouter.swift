import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
public final class HostConversationScrollRouter: HostConversationScrollPort {
    private let codex: any HostConversationScrollPort
    private let claude: any HostConversationScrollPort
    private var active: (any HostConversationScrollPort)?

    public init(codex: any HostConversationScrollPort, claude: any HostConversationScrollPort) {
        self.codex = codex
        self.claude = claude
    }

    public func prepare(for anchor: JumpAnchor) throws(HostConversationScrollError) {
        let next: any HostConversationScrollPort
        switch anchor {
        case .application(.codexThread): next = codex
        case .application(.claudeDesktopSession): next = claude
        default:
            resetTarget()
            throw .unsupportedHost
        }
        if let active, active !== next { active.resetTarget() }
        active = nil
        do {
            try next.prepare(for: anchor)
            active = next
        } catch {
            next.resetTarget()
            throw error
        }
    }

    public func scroll(pixels: Int) throws(HostConversationScrollError) {
        guard let active else { throw .targetChanged }
        try active.scroll(pixels: pixels)
    }

    public func clearTarget() { active?.clearTarget() }

    public func resetTarget() {
        codex.resetTarget()
        claude.resetTarget()
        active = nil
    }
}
