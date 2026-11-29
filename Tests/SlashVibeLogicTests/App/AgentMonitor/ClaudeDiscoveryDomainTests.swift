import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Claude session-level discovery domain ("discovered ⇒ actionable", mirrors Codex `cliHeldPaths`;
/// discovery goes through the manifest stream — registry source = CLI component, GUI store source = GUI component):
///
/// Invariant: a persisted discovery of transcript / GUI-only must satisfy
/// **registry-held ∨ (desktop app running ∧ GUI list member)** — otherwise a card with neither an anchor nor a holder
/// would get mixed into presence, and once liveness keeps it alive via the GUI list, jumping stays broken permanently.
///
/// Regression prototype (observed bug): open SlashVibe first (terminal claude alive, GUI not open) → the gate lets it through via
/// process existence → the transcripts of the last 24h all get cards indiscriminately, and anchor inference is all nil (the GUI fallback needs the
/// app running) → then open the Claude desktop app → liveness keeps the anchorless cards alive via the list → jumping fails.
@Suite struct ClaudeDiscoveryDomainTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)

    /// Mutable world switches (written sequentially by the test thread, read by actor closures).
    private final class MutableWorld: @unchecked Sendable {
        var guiRunning: Bool
        init(guiRunning: Bool) {
            self.guiRunning = guiRunning
        }
    }

    /// Advanceable clock (required by the out-of-window cases: the window criterion moves with time, and a frozen clock cannot express
    /// "after eviction the manifest re-projection is rejected by the window gate").
    private final class MutableClock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private static func startedKeys(_ observations: [AgentObservation]) -> Set<String> {
        Set(observations.compactMap { observation in
            guard case .session(.started) = observation.payload else { return nil }
            return observation.sessionID.productSessionID
        })
    }

    /// The `occurredAt` of the `started` observation for the given session (for asserting the claim fact source).
    private static func startedOccurredAt(
        _ observations: [AgentObservation], session: String
    ) -> Date? {
        observations.first { observation in
            guard case .session(.started) = observation.payload,
                  observation.sessionID.productSessionID == session else { return false }
            return true
        }?.occurredAt
    }

    private static func anchorPayloads(
        _ observations: [AgentObservation], session: String
    ) -> [JumpAnchor] {
        observations.compactMap { observation in
            guard observation.sessionID.productSessionID == session,
                  case .session(.jumpAnchor(let anchor)) = observation.payload else { return nil }
            return anchor
        }
    }

    private func transcriptLine(
        name: String, timestamp: String = "2026-07-31T08:28:54.487Z"
    ) -> String {
        """
        {"type":"user","promptId":"turn-\(name)","message":{"content":"hello"},\
        "origin":{"kind":"human"},"timestamp":"\(timestamp)","cwd":"/tmp/proj"}
        """
    }

    // MARK: - Discovery predicate

    @Test
    func cliModeDiscoversOnlyHeldTranscripts() async throws {
        // Half-open state (terminal claude alive, GUI not open): only registry-held transcripts
        // are discoverable — other in-window files get no card (neither an anchor nor a holder).
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { false },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "held-0001", lines: [transcriptLine(name: "held-0001")],
                modifiedAt: Self.now)
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "unheld-0002", lines: [transcriptLine(name: "unheld-0002")],
                modifiedAt: Self.now)
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs, pid: 6001, sessionID: "held-0001", startedAt: Self.now)
        }
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()

        #expect(Self.startedKeys(observations) == ["held-0001"])
        #expect(await world.ingress.mappedRolloutFiles().count == 1)
    }

    @Test
    func cliModeWithUnavailableRegistryDiscoversNothing() async throws {
        // Registry unavailable (directory missing) → CLI mode narrows silently (same semantics as the liveness evidence protocol):
        // no entries means no discovery.
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { false },
            clock: { Self.now }
        ) { dirs in
            // The harness builds an empty registry directory by default; this case tests the "unavailable" narrowing (directory missing),
            // so remove it explicitly.
            try FileManager.default.removeItem(at: dirs.sessionsDir)
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "silent-0001", lines: [transcriptLine(name: "silent-0001")],
                modifiedAt: Self.now)
        }
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()

        #expect(observations.isEmpty)
        #expect(await world.ingress.mappedRolloutFiles().isEmpty)
    }

    @Test
    func guiModeDiscoversListedTranscriptsWithDeepLinkAnchor() async throws {
        // GUI running: list members are discoverable and pair the deep link directly (membership is the discovery condition);
        // non-members (not held) get no card.
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { true },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "listed-0001", lines: [transcriptLine(name: "listed-0001")],
                modifiedAt: Self.now)
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "unlisted-0002", lines: [transcriptLine(name: "unlisted-0002")],
                modifiedAt: Self.now)
            try ClaudeReadLayerWorld.writeGuiEntry(dirs: dirs, cliSessionID: "listed-0001")
        }
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()

        #expect(Self.startedKeys(observations) == ["listed-0001"])
        #expect(Self.anchorPayloads(observations, session: "listed-0001")
            == [.application(.claudeDesktopSession(sessionID: "listed-0001"))])
    }

    @Test
    func heldTranscriptPrefersResolvedTerminalAnchor() async throws {
        // Held + GUI list member: the anchor goes through inference (CLI first, jump to the CLI), the deep link is only a fallback.
        let terminalAnchor = JumpAnchor.terminal(.application(.ghostty))
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { true },
            anchorResolver: { _ in terminalAnchor },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "both-0001", lines: [transcriptLine(name: "both-0001")],
                modifiedAt: Self.now)
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs, pid: 6001, sessionID: "both-0001", startedAt: Self.now)
            try ClaudeReadLayerWorld.writeGuiEntry(dirs: dirs, cliSessionID: "both-0001")
        }
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()

        #expect(Self.startedKeys(observations) == ["both-0001"])
        #expect(Self.anchorPayloads(observations, session: "both-0001") == [terminalAnchor])
    }

    @Test
    func heldTranscriptWithoutResolvableAnchorStaysAnchorless() async throws {
        // Held but inference fails (VS Code integrated terminal etc.) and not in the list → honestly anchorless
        //(heldWithoutAnchor: a live process is perceivable, there is just no way to jump precisely).
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { false },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "vscode-0001", lines: [transcriptLine(name: "vscode-0001")],
                modifiedAt: Self.now)
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs, pid: 6001, sessionID: "vscode-0001", startedAt: Self.now)
        }
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()

        #expect(Self.startedKeys(observations) == ["vscode-0001"])
        #expect(Self.anchorPayloads(observations, session: "vscode-0001").isEmpty)
    }

    @Test
    func heldAnchorlessTranscriptBackfillsGuiDeepLinkWhenAppOpens() async throws {
        // First discovered in a host such as VS Code where the terminal target cannot be inferred precisely: heldWithoutAnchor is allowed.
        // After the same session later enters the running GUI list, the target is known to exist, so a deep link must be added once;
        // already tracked cannot be a reason to skip the anchor top-up forever. The discovery carrier of GUI open = GUI store source
        // TTL repeated delivery (reconcile direct drive).
        let toggle = MutableWorld(guiRunning: false)
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { toggle.guiRunning },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "vscode-to-gui", lines: [transcriptLine(name: "vscode-to-gui")],
                modifiedAt: Self.now)
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs, pid: 6001, sessionID: "vscode-to-gui", startedAt: Self.now)
            try ClaudeReadLayerWorld.writeGuiEntry(dirs: dirs, cliSessionID: "vscode-to-gui")
        }
        defer { Task { await world.teardown() } }

        let first = await world.flatBatches()
        #expect(Self.startedKeys(first) == ["vscode-to-gui"])
        #expect(Self.anchorPayloads(first, session: "vscode-to-gui").isEmpty)

        toggle.guiRunning = true
        await world.reconcileSources()
        let second = await world.flatBatches()
        #expect(Self.startedKeys(second).isEmpty)
        #expect(Self.anchorPayloads(second, session: "vscode-to-gui")
            == [.application(.claudeDesktopSession(sessionID: "vscode-to-gui"))])

        // One-time anchoring: repeated delivery after the top-up is not re-sent.
        await world.reconcileSources()
        let third = await world.flatBatches()
        #expect(Self.anchorPayloads(third, session: "vscode-to-gui").isEmpty)
    }

    // MARK: - GUI-only path

    @Test
    func guiOnlySessionDiscoveredWithDeepLinkOnlyWhenAppRuns() async throws {
        // Only a GUI session file and no transcript: discovered only while the app runs (list files are leftovers on
        // disk, not presence evidence), and discovery pairs the deep link. App closed → no card.
        let toggle = MutableWorld(guiRunning: false)
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { toggle.guiRunning },
            clock: { Self.now }
        ) { dirs in
            try ClaudeReadLayerWorld.writeGuiEntry(dirs: dirs, cliSessionID: "gui-only-0001")
        }
        defer { Task { await world.teardown() } }

        #expect(await world.flatBatches().isEmpty)
        #expect(await world.ingress.mappedRolloutFiles().isEmpty)

        toggle.guiRunning = true
        await world.reconcileSources()
        let observations = await world.flatBatches()

        #expect(Self.startedKeys(observations) == ["gui-only-0001"])
        #expect(Self.anchorPayloads(observations, session: "gui-only-0001")
            == [.application(.claudeDesktopSession(sessionID: "gui-only-0001"))])
    }

    // MARK: - Admission window (shared by both observation modes)

    @Test(arguments: ["listedWithTranscript", "guiOnly"])
    func staleSessionIsRejectedInBothObservationModes(scenario: String) async throws {
        // Activity time beyond the admission window (a last-week session in the GUI sidebar): list member ∧ transcript
        // present is still not admitted — membership is a discovery predicate and does not exempt the activity window narrowing; the transcript's
        // A fresh mtime (touched when the GUI loads it) is not activity evidence. A list member without a transcript
        // out of the window is rejected as well: the window gate comes before the observation mode forks, GUI-only is not a gate-free channel.
        let withTranscript = scenario == "listedWithTranscript"
        let name = withTranscript ? "stale-listed" : "stale-guionly"
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { true },
            clock: { Self.now }
        ) { dirs in
            if withTranscript {
                _ = try ClaudeReadLayerWorld.writeTranscript(
                    dirs: dirs, name: name, lines: [transcriptLine(name: name)],
                    modifiedAt: Self.now)
            }
            try ClaudeReadLayerWorld.writeGuiEntry(
                dirs: dirs, cliSessionID: name,
                lastActivityAt: Self.now.addingTimeInterval(-AgentMonitorConstants.recentSessionWindow - 3_600))
        }
        defer { Task { await world.teardown() } }

        #expect(await world.flatBatches().isEmpty)
        #expect(await world.ingress.mappedRolloutFiles().isEmpty)
    }

    @Test
    func guiOnlyClaimCarriesStoreCreatedAt() async throws {
        // The occurredAt of a GUI-only discovery claim = the store's createdAt (the session's real start time,
        // convention of `AgentPresenceClaim.occurredAt`); the discovery time is only a fallback when missing.
        let createdAt = Self.now.addingTimeInterval(-2 * 3_600)
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { true },
            clock: { Self.now }
        ) { dirs in
            try ClaudeReadLayerWorld.writeGuiEntry(
                dirs: dirs, cliSessionID: "fresh-guionly",
                lastActivityAt: Self.now.addingTimeInterval(-1_800),
                createdAt: createdAt)
        }
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()
        #expect(Self.startedKeys(observations) == ["fresh-guionly"])
        #expect(Self.startedOccurredAt(observations, session: "fresh-guionly") == createdAt)
    }

    @Test
    func staleGuiOnlySessionIsEvictedAfterWindow() async throws {
        // GUI-only and tracked are subject to the same over-age read stop: silently leaving the window after admission → removed from GUI-only tracking,
        // no event sent to the reducer layer (hiding belongs to the display formula's freshness). The clock must advance accordingly — under a frozen clock
        // manifest re-projection (a late FSEvents event / TTL reconcile) would make a read-stopped entry pass the gate again, whereas in the real world
        // it does not (the clock runs and stale entries are rejected).
        let clock = MutableClock(Self.now)
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { true },
            clock: { clock.now }
        ) { dirs in
            try ClaudeReadLayerWorld.writeGuiEntry(
                dirs: dirs, cliSessionID: "aging-guionly",
                lastActivityAt: Self.now.addingTimeInterval(-1_800))
        }
        defer { Task { await world.teardown() } }

        #expect(await world.flatBatches().contains { $0.payload == .session(.started) })
        #expect(await world.ingress.isTrackingGuiOnly(sessionKey: "aging-guionly"))

        await world.evictStale(now: clock.now)
        let freshTick = await world.flatBatches()
        #expect(!freshTick.contains { $0.payload == .session(.ended) })
        #expect(await world.ingress.isTrackingGuiOnly(sessionKey: "aging-guionly"))

        clock.now = Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 60)
        await world.evictStale(now: clock.now)
        #expect(!(await world.flatBatches().contains { $0.payload == .session(.ended) }))
        #expect(!(await world.ingress.isTrackingGuiOnly(sessionKey: "aging-guionly")))

        // After a read stop, manifest re-projection does not revive it: the same entry is already stale against the advanced clock, and the window gate rejects it.
        await world.reconcileSources()
        let reDelivered = await world.flatBatches()
        #expect(!reDelivered.contains { $0.payload == .session(.started) })
        #expect(await world.ingress.mappedRolloutFiles().isEmpty)
    }

    @Test
    func resumedOldSessionWithFreshRegistryWriteIsRejected() async throws {
        // Registry updatedAt = launch write (opening an old session in the GUI launches a host process), not
        // turn evidence — admission is checked against the timestamp of the transcript's last real turn line, and an old turn line
        // beyond the window is rejected (observed bug: last-week sessions got mixed in via this path).
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { false },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "resumed-old",
                lines: [transcriptLine(name: "resumed-old", timestamp: "2026-06-01T00:00:00.000Z")],
                modifiedAt: Self.now)
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs, pid: 6001, sessionID: "resumed-old",
                startedAt: Self.now.addingTimeInterval(-1_800),
                updatedAt: Self.now.addingTimeInterval(-1_800))
        }
        defer { Task { await world.teardown() } }

        #expect(await world.flatBatches().isEmpty)
        #expect(await world.ingress.mappedRolloutFiles().isEmpty)
    }

    @Test
    func activeSessionWithFreshTurnLineIsAdmittedDespiteStaleRegistryWrite() async throws {
        // The source-of-truth check does not wrongly kill truly active sessions: updatedAt is stale (not written again after launch) but the transcript has
        // a fresh turn line (e.g. continued by a terminal resume) → admitted as usual.
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { false },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "active-turn",
                lines: [transcriptLine(name: "active-turn", timestamp: "2026-07-02T14:00:00.000Z")],
                modifiedAt: Self.now.addingTimeInterval(-1_800))
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs, pid: 6001, sessionID: "active-turn",
                startedAt: Self.now.addingTimeInterval(-30 * 86_400),
                updatedAt: Self.now.addingTimeInterval(-30 * 86_400))
        }
        defer { Task { await world.teardown() } }

        #expect(await world.flatBatches().contains { $0.payload == .session(.started) })
        #expect(await world.ingress.mappedRolloutFiles().count == 1)
    }

    // MARK: - User scenario regression (open SlashVibe first, then the GUI)

    @Test
    func lateGuiOpeningDiscoversListedSessionsWithAnchors() async throws {
        // Full timeline of the observed bug: when SlashVibe starts, terminal claude is alive (gate open, GUI closed)
        // → only held sessions get cards (terminal anchor); then the desktop app opens → the GUI store source TTL re-projects
        // list members for supplementary discovery and pairs the deep link directly (if deep link pairing fails it yields an anchorless card and jumping breaks permanently).
        let terminalAnchor = JumpAnchor.terminal(.application(.appleTerminal))
        let toggle = MutableWorld(guiRunning: false)
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { toggle.guiRunning },
            anchorResolver: { id in id.productSessionID == "terminal-held" ? terminalAnchor : nil },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "terminal-held", lines: [transcriptLine(name: "terminal-held")],
                modifiedAt: Self.now)
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs, name: "gui-imported", lines: [transcriptLine(name: "gui-imported")],
                modifiedAt: Self.now)
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs, pid: 6001, sessionID: "terminal-held", startedAt: Self.now)
            try ClaudeReadLayerWorld.writeGuiEntry(dirs: dirs, cliSessionID: "terminal-held")
            try ClaudeReadLayerWorld.writeGuiEntry(dirs: dirs, cliSessionID: "gui-imported")
        }
        defer { Task { await world.teardown() } }

        let first = await world.flatBatches()
        #expect(Self.startedKeys(first) == ["terminal-held"])
        #expect(Self.anchorPayloads(first, session: "terminal-held") == [terminalAnchor])

        toggle.guiRunning = true
        await world.reconcileSources()
        let second = await world.flatBatches()

        // gui-imported is discovered supplementarily via GUI list membership + deep link; terminal-held is already tracked
        // and not re-sent (one-time anchoring semantics unchanged).
        #expect(Self.startedKeys(second) == ["gui-imported"])
        #expect(Self.anchorPayloads(second, session: "gui-imported")
            == [.application(.claudeDesktopSession(sessionID: "gui-imported"))])
        #expect(Self.anchorPayloads(second, session: "terminal-held").isEmpty)
    }
}
