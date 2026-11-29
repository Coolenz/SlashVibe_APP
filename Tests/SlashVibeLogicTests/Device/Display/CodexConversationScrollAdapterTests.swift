import AppKit
import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure

@MainActor
@Suite
struct CodexConversationScrollAdapterTests {
    final class Observation: ConversationScrollWindowSubscription {
        var cancelled = false
        func cancel() { cancelled = true }
    }

    @MainActor
    private final class Fixture {
        let node = AXUIElementCreateApplication(99999)
        var resolutions = 0
        var frame = CGRect(x: 100, y: 50, width: 1000, height: 800)
        var offset = CGPoint(x: 600, y: 300)
        var pid: pid_t? = 99999
        var failResolution = false
        var changes: (@MainActor (ConversationScrollWindowChange) -> Void)?
        var observations: [Observation] = []
        var points: [CGPoint] = []
        lazy var adapter = CodexConversationScrollAdapter(
            resolveTarget: { [unowned self] in
                resolutions += 1
                if failResolution { throw HostConversationScrollError.targetUnavailable }
                return ConversationScrollTarget(pid: 99999, window: node, windowFrame: frame, relativePoint: offset)
            },
            observeWindow: { [unowned self] _, callback in
                changes = callback
                let observation = Observation()
                observations.append(observation)
                return observation
            },
            frontmostPID: { [unowned self] in pid },
            sendPixels: { [unowned self] _, point in points.append(point) },
            isTrusted: { true }
        )
    }
    private let first = JumpAnchor.application(.codexThread(id: "first"))

    @Test
    func moveAcrossDisplaysTranslatesRelativePointWithoutResolution() throws {
        let f = Fixture()
        try f.adapter.prepare(for: first)
        f.changes?(.moved(CGRect(x: -1400, y: -800, width: 1000, height: 800)))
        try f.adapter.scroll(pixels: 8)
        #expect(f.resolutions == 1)
        #expect(f.points == [CGPoint(x: -800, y: -500)])
    }

    @Test
    func resizeAutomaticallyRecalibratesBeforeAnotherPixelIsSent() throws {
        let f = Fixture()
        try f.adapter.prepare(for: first)
        f.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        f.offset = CGPoint(x: 450, y: 200)
        f.changes?(.resized)
        try f.adapter.scroll(pixels: 8)
        #expect(f.resolutions == 2 && f.observations[0].cancelled)
        #expect(f.points == [CGPoint(x: 450, y: 200)])
    }

    @Test
    func failedResizeCannotDeliverToOldPoint() throws {
        let f = Fixture()
        try f.adapter.prepare(for: first)
        f.failResolution = true
        f.changes?(.resized)
        #expect(throws: HostConversationScrollError.targetChanged) { try f.adapter.scroll(pixels: 8) }
        #expect(f.points.isEmpty)
        f.failResolution = false
        try f.adapter.prepare(for: first)
        try f.adapter.scroll(pixels: 8)
        #expect(f.resolutions == 3 && f.points.count == 1)
    }

    @Test
    func newSessionAndFocusChangeDiscardOldCalibration() throws {
        let f = Fixture()
        try f.adapter.prepare(for: first)
        f.adapter.resetTarget()
        #expect(f.observations[0].cancelled)
        try f.adapter.prepare(for: .application(.codexThread(id: "second")))
        #expect(f.resolutions == 2)
        f.changes?(.focusChanged)
        #expect(throws: HostConversationScrollError.targetChanged) { try f.adapter.scroll(pixels: 8) }
        #expect(f.points.isEmpty)
    }

    @Test
    func foregroundGuardStopsWithoutQueryingOrSending() throws {
        let f = Fixture()
        try f.adapter.prepare(for: first)
        f.pid = 123
        #expect(throws: HostConversationScrollError.targetChanged) { try f.adapter.scroll(pixels: 8) }
        #expect(f.resolutions == 1 && f.points.isEmpty)
    }
}
