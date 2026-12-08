import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// `AgentRead.channelResult`: the one decision from a read of the agent program's files to the channel result, for every channel that
/// reads such files (design/mechanisms.md "Liveness evidence source protocol").
@Suite struct AgentReadTests {

    private static let identity = AgentProcessIdentity(
        pid: 50545, launchTime: Date(timeIntervalSince1970: 1_783_000_000), kind: .cliWindow)

    @Test
    func aReadIsJudgedByTheChannel() {
        // The channel's own judgment sees the value and decides alone.
        let read = AgentRead<Int>.read(7)

        let held = read.channelResult(reliability: .bestEffort) { value in
            value == 7 ? .held(Self.identity, reliability: .bestEffort) : .absent(.bestEffort)
        }
        let absent = read.channelResult(reliability: .authoritative) { _ in .absent(.authoritative) }

        #expect(held == .held(Self.identity, reliability: .bestEffort))
        #expect(absent == .absent(.authoritative))
    }

    @Test(arguments: [ProbeSignalReliability.authoritative, .bestEffort])
    func aMissingSourceHoldsNothingWithTheChannelsReliability(reliability: ProbeSignalReliability) {
        // A judge that answered would leave the channel silent, so the result proves it did not run.
        let result = AgentRead<Int>.missing.channelResult(reliability: reliability) { _ in .silent }

        #expect(result == .absent(reliability))
    }

    @Test(arguments: [
        "unreadable",
        "notRead",
    ])
    func anUnreadableOrUnreadSourceLeavesTheChannelSilent(state: String) {
        // A judge that answered would report a held or an absent session, so the result proves it did not run.
        let read: AgentRead<Int> = state == "unreadable" ? .unreadable(reason: "format changed") : .notRead

        let result = read.channelResult(reliability: .authoritative) { _ in .absent(.authoritative) }

        #expect(result == .silent)
    }

    @Test
    func mapKeepsHowTheReadEnded() {
        let double: (Int) -> Int = { $0 * 2 }

        #expect(AgentRead<Int>.read(7).map(double) == .read(14))
        #expect(AgentRead<Int>.missing.map(double) == .missing)
        #expect(AgentRead<Int>.unreadable(reason: "why").map(double) == .unreadable(reason: "why"))
        #expect(AgentRead<Int>.notRead.map(double) == .notRead)
    }
}
