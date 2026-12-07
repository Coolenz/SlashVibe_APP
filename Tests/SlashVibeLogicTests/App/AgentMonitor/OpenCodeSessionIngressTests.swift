import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// What is specific to `OpenCodeSessionIngress` (design/agents/opencode.md "Discovery" and "Eviction"): the discovery condition
/// below the gate, the anchor host, and the eviction gate. The discovery gate itself is `IngressGateConformanceTests`.
@Suite struct OpenCodeSessionIngressTests {

    /// Session activity times are relative to this clock (the display window is 7 days in Debug builds).
    private static let now = Date(timeIntervalSince1970: 1_783_001_000)

    private func sessionStartedIDs(_ batches: [[AgentObservation]]) -> Set<String> {
        var ids = Set<String>()
        for observation in batches.flatMap({ $0 }) {
            if case .session(.started) = observation.payload {
                ids.insert(observation.sessionID.productSessionID)
            }
        }
        return ids
    }

    /// The host of the most recent anchor observation of a session (for duplicate anchors in the same beat, take any one).
    private func anchorHost(_ batches: [[AgentObservation]], sessionID: String) -> TerminalHost? {
        for observation in batches.flatMap({ $0 }).reversed() {
            if observation.sessionID.productSessionID == sessionID,
               case .session(.jumpAnchor(.terminal(.openCodeSession(let host, _)))) = observation.payload {
                return host
            }
        }
        return nil
    }

    @Test
    func tuiPresenceDiscoversManifestWindowSessions() async throws {
        // A TUI parked on the home page (sessionID nil) also counts as "present": all unarchived sessions within the display window pass the gate.
        let world = try await OpenCodeReadLayerWorld.make(
            now: Self.now,
            sessions: [
                (id: "ses-a", idleMSAgo: 10_000, archived: false),
                (id: "ses-b", idleMSAgo: 50_000, archived: false),
                (id: "ses-arch", idleMSAgo: 10_000, archived: true),
            ],
            viewers: [(pid: 101, sessionID: nil, updatedAtMSAgo: 1_000, termProgram: "iTerm.app")]
        )
        defer { Task { await world.teardown() } }
        _ = await world.drainBatches()

        await world.refresh()
        let batches = await world.drainBatches()
        let observations = batches.flatMap { $0 }
        #expect(sessionStartedIDs(batches) == ["ses-a", "ses-b"])  // archived rows are not discovered
        #expect(anchorHost(batches, sessionID: "ses-a") == .iTerm)
        // Discovered ⇒ actionable: besides started, a descriptor (title + working directory) is carried.
        let hasDescriptor = observations.contains {
            if case .session(.descriptor(let descriptor)) = $0.payload,
               $0.sessionID.productSessionID == "ses-a" {
                return descriptor.title == "Title ses-a" && descriptor.workingDirectory == "/tmp/ses-a"
            }
            return false
        }
        #expect(hasDescriptor)
    }

    @Test
    func anchorHostPrefersViewingTuiThenMostRecent() async throws {
        // The TUI currently displaying that session (iTerm) first; a session not being displayed takes the most recently switched TUI
        // (ghostty, newer updatedAt) — same rule as jumpTarget(sessionID:).
        let world = try await OpenCodeReadLayerWorld.make(
            now: Self.now,
            sessions: [
                (id: "ses-a", idleMSAgo: 10_000, archived: false),
                (id: "ses-b", idleMSAgo: 20_000, archived: false),
            ],
            viewers: [
                (pid: 201, sessionID: nil, updatedAtMSAgo: 1_000, termProgram: "ghostty"),
                (pid: 202, sessionID: "ses-a", updatedAtMSAgo: 60_000, termProgram: "iTerm.app"),
            ]
        )
        defer { Task { await world.teardown() } }
        _ = await world.drainBatches()

        await world.refresh()
        let batches = await world.drainBatches()
        #expect(anchorHost(batches, sessionID: "ses-a") == .iTerm)  // the TUI currently displaying it
        #expect(anchorHost(batches, sessionID: "ses-b") == .ghostty)  // the most recently switched TUI
    }

    @Test
    func overAgeSessionStopsBeingTrackedOnlyWhileTuiRuns() async throws {
        // A live TUI is the gate of over-age eviction (design/agents/opencode.md "Discovery"): with no TUI a session past the window
        // stays tracked, with a TUI it is dropped, and nothing reaches the reduction layer either way
        // (design/perception.md "Display formula").
        let viewer: OpenCodeReadLayerWorld.ViewerFixture = (pid: 101, sessionID: nil, updatedAtMSAgo: 1_000, termProgram: "iTerm.app")
        let world = try await OpenCodeReadLayerWorld.make(
            now: Self.now,
            sessions: [(id: "ses-a", idleMSAgo: 10_000, archived: false)],
            viewers: [viewer]
        )
        defer { Task { await world.teardown() } }
        _ = await world.drainBatches()
        await world.refresh()
        _ = await world.drainBatches()
        #expect(await world.ingress.trackedSessionIDs() == ["ses-a"])

        let later = Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 3_600)
        try world.setViewer(nil)
        await world.evictStale(at: later)
        #expect(await world.ingress.trackedSessionIDs() == ["ses-a"])

        try world.setViewer(viewer)
        await world.evictStale(at: later)
        #expect(await world.ingress.trackedSessionIDs().isEmpty)
        #expect(await world.drainBatches().allSatisfy(\.isEmpty))
    }
}
