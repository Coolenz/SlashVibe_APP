import AppKit
import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure
@testable import SlashVibeApplication

@MainActor
@Suite
struct ClaudeConversationScrollAdapterTests {
    final class Observation: ConversationScrollWindowSubscription {
        var cancelled = false
        func cancel() { cancelled = true }
    }
    @MainActor
    private final class Fixture {
        var trusted = true
        var current = true
        var resolutions = 0
        var pixels: [Int] = []
        var changed: (@MainActor () -> Void)?
        var observations: [Observation] = []
        lazy var adapter = ClaudeConversationScrollAdapter(resolve: { [unowned self] _ in
            resolutions += 1
            return ConversationScrollTarget(pid: 99999, window: AXUIElementCreateApplication(99999),
                windowFrame: CGRect(x: 0, y: 0, width: 1000, height: 800), relativePoint: CGPoint(x: 600, y: 300))
        }, current: { [unowned self] _, _ in current },
        send: { [unowned self] value, _ in pixels.append(value) }, trusted: { [unowned self] in trusted },
        observe: { [unowned self] _, callback in
            changed = callback
            let observation = Observation()
            observations.append(observation)
            return observation
        })
    }
    private let anchor = JumpAnchor.application(.claudeDesktopSession(sessionID: "cli"))

    @Test func requiresExactBoundSessionAndPermission() throws {
        let f = Fixture()
        #expect(throws: HostConversationScrollError.targetUnavailable) { try f.adapter.prepare(for: anchor) }
        f.adapter.bind(cliSessionID: "other", guiSessionID: "gui")
        #expect(throws: HostConversationScrollError.targetUnavailable) { try f.adapter.prepare(for: anchor) }
        f.adapter.bind(cliSessionID: "cli", guiSessionID: "gui")
        f.trusted = false
        #expect(throws: HostConversationScrollError.permissionMissing) { try f.adapter.prepare(for: anchor) }
        #expect(f.resolutions == 0 && f.pixels.isEmpty)
    }

    @Test func reentryResolvesAgainAndLostSessionCannotSend() throws {
        let f = Fixture()
        f.adapter.bind(cliSessionID: "cli", guiSessionID: "gui")
        try f.adapter.prepare(for: anchor)
        try f.adapter.scroll(pixels: -10)
        f.adapter.clearTarget()
        #expect(throws: HostConversationScrollError.targetChanged) { try f.adapter.scroll(pixels: 10) }
        try f.adapter.prepare(for: anchor)
        #expect(f.resolutions == 2 && f.observations[0].cancelled)
        f.current = false
        #expect(throws: HostConversationScrollError.targetChanged) { try f.adapter.scroll(pixels: 10) }
        f.current = true
        #expect(throws: HostConversationScrollError.targetChanged) { try f.adapter.scroll(pixels: 10) }
        #expect(f.pixels == [-10])
    }

    @Test func windowChangeAndPermissionRevocationInvalidateTarget() throws {
        let f = Fixture()
        f.adapter.bind(cliSessionID: "cli", guiSessionID: "gui")
        try f.adapter.prepare(for: anchor)
        f.changed?()
        #expect(throws: HostConversationScrollError.targetChanged) { try f.adapter.scroll(pixels: 10) }
        try f.adapter.prepare(for: anchor)
        f.trusted = false
        #expect(throws: HostConversationScrollError.targetChanged) { try f.adapter.scroll(pixels: 10) }
        #expect(f.pixels.isEmpty)
    }

    @Test func calibrationRejectsSidebarComposerOverlapAndAmbiguity() {
        let window = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let composer = CGRect(x: 320, y: 650, width: 600, height: 100)
        let body = CGRect(x: 300, y: 100, width: 650, height: 500)
        let sidebar = CGRect(x: 0, y: 100, width: 250, height: 650)
        #expect(ClaudeConversationScrollCalibration.point(window: window, composers: [composer], areas: [body, sidebar]) == CGPoint(x: 620, y: 350))
        #expect(ClaudeConversationScrollCalibration.point(window: window, composers: [composer], areas: [window]) == nil)
        #expect(ClaudeConversationScrollCalibration.point(window: window, composers: [composer], areas: [body, body]) == nil)
        #expect(ClaudeConversationScrollCalibration.point(window: window, composers: [], areas: [body]) == nil)
    }

    @Test func sessionURLsMustMatchExactLocalSession() throws {
        #expect(ClaudeConversationScrollTargetResolver.matches(try #require(URL(string: "https://claude.ai/epitaxy/local_gui")), guiSessionID: "gui"))
        #expect(!ClaudeConversationScrollTargetResolver.matches(try #require(URL(string: "https://claude.ai/epitaxy/local_other")), guiSessionID: "gui"))
        #expect(!ClaudeConversationScrollTargetResolver.matches(try #require(URL(string: "https://example.com/epitaxy/local_gui")), guiSessionID: "gui"))
    }
    @Test func simulatedClaudeGestureTraversesCoordinatorRouterAndAdapter() throws {
        let f = Fixture()
        f.adapter.bind(cliSessionID: "cli", guiSessionID: "gui")
        let router = HostConversationScrollRouter(codex: f.adapter, claude: f.adapter)
        let coordinator = HostConversationScrollCoordinator(port: router, canScroll: { _ in true },
                                                            log: { _, _ in }, automaticFrames: false)
        func directive(_ direction: USBInputReport.HostScroll) -> HostScrollDirective {
            HostScrollDirective(direction: direction,
                target: direction == .none ? nil : USBInputReport.Target(taskID: 10, snapshotNumber: 20))
        }
        coordinator.receive(directive(.down), anchor: anchor, now: 0)
        coordinator.tick(now: 0)
        coordinator.tick(now: 0.05)
        #expect(!f.pixels.isEmpty && f.pixels.allSatisfy { $0 > 0 })
        coordinator.receive(directive(.none), anchor: anchor, now: 0.06)
        coordinator.tick(now: 0.5)
        let stoppedCount = f.pixels.count
        coordinator.tick(now: 1)
        #expect(f.pixels.count == stoppedCount)
        coordinator.receive(directive(.up), anchor: anchor, now: 1.1)
        coordinator.tick(now: 1.1)
        coordinator.tick(now: 1.4)
        #expect(f.pixels.last.map { $0 < 0 } == true)
        f.current = false
        coordinator.tick(now: 1.45)
        let lostCount = f.pixels.count
        f.current = true
        coordinator.tick(now: 1.5)
        #expect(f.pixels.count == lostCount)
        coordinator.cancel()
        coordinator.tick(now: 1.6)
        #expect(f.pixels.count == lostCount)
    }

}
