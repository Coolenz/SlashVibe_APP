import Foundation
import SlashVibeDomain
import Testing

/// Probe-merge three-value rule (design/mechanisms.md "Liveness evidence source protocol"):
/// any held wins (binding = the first held in channel order, identity and reliability both taken from that channel), full-coverage
/// absent takes the most conservative threshold, silent with no held freezes.
@Suite struct ProbeMergeTests {

    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private func cliHeld(pid: Int32 = 20) -> ProbeResult {
        .held(
            AgentProcessIdentity(pid: pid, launchTime: baseTime, kind: .cliWindow),
            reliability: .bestEffort)
    }

    private func guiHeld(pid: Int32 = 10) -> ProbeResult {
        .held(
            AgentProcessIdentity(pid: pid, launchTime: baseTime, kind: .guiApp),
            reliability: .authoritative)
    }

    @Test
    func doubleHoldBindsFirstChannelInDeclaredOrder() {
        // Claude channel order (registry CLI first): dual holding binds the agent process executing that turn.
        let claudeOrder = ProbeMerge.merge([cliHeld(), guiHeld()])
        guard case let .alive(identity, reliability) = claudeOrder else {
            Issue.record("expected any-held to win")
            return
        }
        #expect(identity.pid == 20)
        #expect(identity.kind == .cliWindow)
        #expect(reliability == .bestEffort)

        // Codex channel order (GUI first): once the GUI is open everything is reachable.
        let codexOrder = ProbeMerge.merge([guiHeld(), cliHeld()])
        guard case let .alive(guiIdentity, guiReliability) = codexOrder else {
            Issue.record("expected any-held to win")
            return
        }
        #expect(guiIdentity.pid == 10)
        #expect(guiIdentity.kind == .guiApp)
        #expect(guiReliability == .authoritative)
    }

    enum HoldBeatsRow: Sendable, CaseIterable {
        case absence
        case silence
    }

    @Test(arguments: HoldBeatsRow.allCases)
    func anyHoldBeatsAbsenceAndSilence(row: HoldBeatsRow) {
        // Neither absence nor silence is a deterministic signal: one channel holding wins (identity and reliability come from that channel).
        let merged: MergedLiveness
        switch row {
        case .absence:
            merged = ProbeMerge.merge([.absent(.authoritative), cliHeld(pid: 33)])
        case .silence:
            merged = ProbeMerge.merge([.silent, guiHeld(pid: 7)])
        }
        guard case let .alive(identity, reliability) = merged else {
            Issue.record("expected held to win")
            return
        }
        switch row {
        case .absence:
            #expect(identity.pid == 33)
            #expect(reliability == .bestEffort)
        case .silence:
            #expect(identity.pid == 7)
            #expect(reliability == .authoritative)
        }
    }

    @Test
    func fullCoverageAbsenceTakesMostConservativeThreshold() {
        let merged = ProbeMerge.merge([.absent(.bestEffort), .absent(.authoritative)])
        guard case let .absent(reliability) = merged else {
            Issue.record("expected full-coverage absence")
            return
        }
        #expect(reliability == .bestEffort)

        #expect(ProbeMerge.merge([.absent(.authoritative)]) == .absent(.authoritative))
    }

    @Test
    func silentWithoutHoldFreezes() {
        // Coverage gap present, absence does not count: neither present nor absent is decided.
        #expect(ProbeMerge.merge([.silent, .absent(.authoritative)]) == .frozen)
        #expect(ProbeMerge.merge([.silent]) == .frozen)
        #expect(ProbeMerge.merge([]) == .frozen)
    }
}
