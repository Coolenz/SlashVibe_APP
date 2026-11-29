import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure

@MainActor
@Suite
struct HostConversationScrollRouterTests {
    private final class Port: HostConversationScrollPort {
        var pixels: [Int] = []
        var fails = false
        func prepare(for anchor: JumpAnchor) throws(HostConversationScrollError) {
            if fails { throw .targetUnavailable }
        }
        func scroll(pixels: Int) throws(HostConversationScrollError) { self.pixels.append(pixels) }
        func clearTarget() {}
        func resetTarget() {}
    }

    @Test func failedPreparationCannotDeliverToPreviousHost() throws {
        // The two kinds of anchor each go through their own port.
        let codex = Port(), claude = Port()
        let router = HostConversationScrollRouter(codex: codex, claude: claude)
        try router.prepare(for: .application(.codexThread(id: "one")))
        try router.scroll(pixels: -12)
        try router.prepare(for: .application(.claudeDesktopSession(sessionID: "two")))
        try router.scroll(pixels: 20)
        #expect(codex.pixels == [-12] && claude.pixels == [20])

        // After clearing or resetting, no scrolling to any host.
        router.clearTarget()
        router.resetTarget()
        #expect(throws: HostConversationScrollError.targetChanged) { try router.scroll(pixels: 1) }

        // Preparing the second host fails: nothing is delivered to any host, and the scroll does not land on the previous host either.
        let failingCodex = Port(), failingClaude = Port()
        let failing = HostConversationScrollRouter(codex: failingCodex, claude: failingClaude)
        try failing.prepare(for: .application(.codexThread(id: "one")))
        failingClaude.fails = true
        #expect(throws: HostConversationScrollError.targetUnavailable) {
            try failing.prepare(for: .application(.claudeDesktopSession(sessionID: "two")))
        }
        #expect(throws: HostConversationScrollError.targetChanged) { try failing.scroll(pixels: 1) }
        #expect(failingCodex.pixels.isEmpty && failingClaude.pixels.isEmpty)
    }
}
