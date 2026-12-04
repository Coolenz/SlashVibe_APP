import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Three-state evidence of `OpenCodeEvidenceSource`: when a live
/// TUI exists → all discovered sessions are `held(bestEffort)`, with the identity = the TUI holding that session
/// (the one currently showing it first, otherwise the most recently switched); service running with no TUI → `absent(bestEffort)`;
/// service not running → `absent(authoritative)`.
@Suite struct OpenCodeEvidenceSourceTests {

    private final class StubMapping: RolloutSessionLocationSource, @unchecked Sendable {
        var files: [SessionID: URL]
        init(files: [SessionID: URL]) { self.files = files }
        func mappedRolloutFiles() async -> [SessionID: URL] { files }
    }

    private func makeSource(
        sessions: [String],
        viewers: [(pid: Int32, sessionID: String?, updatedAtMS: Double)],
        serviceRunning: Bool
    ) throws -> OpenCodeEvidenceSource {
        let dirs = try OpenCodeReadLayerHarness.makeDirs()
        for viewer in viewers {
            try OpenCodeReadLayerHarness.writeViewerRecord(
                dirs: dirs,
                pid: viewer.pid,
                sessionID: viewer.sessionID,
                updatedAtMS: viewer.updatedAtMS
            )
        }
        let mapping = StubMapping(files: Dictionary(
            uniqueKeysWithValues: sessions.map {
                (SessionID(product: .openCode, productSessionID: $0), URL(fileURLWithPath: "/tmp/\($0)"))
            }
        ))
        return OpenCodeEvidenceSource(
            mapping: mapping,
            viewers: OpenCodeViewerRegistry(
                directoryURL: dirs.viewersDir,
                launchTime: OpenCodeReadLayerHarness.launchTimeFake()
            ),
            serviceRunning: { serviceRunning }
        )
    }

    @Test
    func tuiPresenceHoldsAllDiscoveredSessions() async throws {
        // A TUI parked on the home page (sessionID nil) also counts as holding: all mapped sessions are held(bestEffort).
        let source = try makeSource(
            sessions: ["ses-a", "ses-b"],
            viewers: [(pid: 101, sessionID: nil, updatedAtMS: 1_783_000_999_000)],
            serviceRunning: true
        )
        let batch = await source.makeBatch()
        #expect(batch.count == 2)
        for evidence in batch {
            guard case .alive(let identity, reliability: .bestEffort) = evidence.liveness else {
                Issue.record("expected held(bestEffort), got \(evidence.liveness)")
                continue
            }
            #expect(identity.pid == 101)
            #expect(identity.kind == .cliWindow)
        }
        await source.shutdown()
    }

    @Test
    func viewingTuiWinsAsHolderIdentity() async throws {
        // Identity selection follows the same rule as jump: the TUI currently showing that session (pid 202) first, other sessions take
        // the most recently switched TUI (pid 201).
        let source = try makeSource(
            sessions: ["ses-a", "ses-b"],
            viewers: [
                (pid: 201, sessionID: nil, updatedAtMS: 1_783_000_999_000),
                (pid: 202, sessionID: "ses-a", updatedAtMS: 1_783_000_940_000),
            ],
            serviceRunning: true
        )
        let batch = await source.makeBatch()
        let byID = Dictionary(uniqueKeysWithValues: batch.map { ($0.sessionID.productSessionID, $0.liveness) })
        guard case .alive(let identityA, _)? = byID["ses-a"] else {
            Issue.record("ses-a expected held, got \(String(describing: byID["ses-a"]))")
            return
        }
        guard case .alive(let identityB, _)? = byID["ses-b"] else {
            Issue.record("ses-b expected held, got \(String(describing: byID["ses-b"]))")
            return
        }
        #expect(identityA.pid == 202)  // the TUI currently showing ses-a
        #expect(identityB.pid == 201)  // the most recently switched TUI
        await source.shutdown()
    }

    enum AbsenceCell: Sendable, CaseIterable {
        /// Service running, no TUI: weak-evidence absence.
        case serviceWithoutTui
        /// Service absent: holding records are not read, authoritative absence.
        case serviceDown
    }

    @Test(arguments: AbsenceCell.allCases)
    func absenceReliabilityFollowsServiceState(cell: AbsenceCell) async throws {
        let source: OpenCodeEvidenceSource
        switch cell {
        case .serviceWithoutTui:
            source = try makeSource(sessions: ["ses-a"], viewers: [], serviceRunning: true)
        case .serviceDown:
            source = try makeSource(
                sessions: ["ses-a"],
                viewers: [(pid: 101, sessionID: "ses-a", updatedAtMS: 1_783_000_999_000)],
                serviceRunning: false
            )
        }
        let batch = await source.makeBatch()
        #expect(batch.count == 1)
        switch cell {
        case .serviceWithoutTui:
            guard case .absent(.bestEffort)? = batch.first?.liveness else {
                Issue.record("expected absent(bestEffort), got \(String(describing: batch.first?.liveness))")
                return
            }
        case .serviceDown:
            // design/agents/opencode.md "Perception": when the service is absent, everything is authoritatively absent.
            guard case .absent(.authoritative)? = batch.first?.liveness else {
                Issue.record("expected absent(authoritative), got \(String(describing: batch.first?.liveness))")
                return
            }
        }
        await source.shutdown()
    }
}
