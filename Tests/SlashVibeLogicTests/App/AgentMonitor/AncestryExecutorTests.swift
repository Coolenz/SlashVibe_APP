import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeApplication

/// `AncestryExecutor` (design/perception.md "A2.4 Zombie-turn check"): the relay's direct parent in the ancestor chain
/// = the agent process that invoked the hook; a chain shorter than two hops, or a hop with no start time → nil.
@Suite struct AncestryExecutorTests {

    private func ancestor(
        pid: Int32, launchTime: Date? = Date(timeIntervalSince1970: 1_783_000_000)
    ) -> AncestorProcess {
        AncestorProcess(pid: pid, launchTime: launchTime, executable: "agent", command: "agent run")
    }

    @Test
    func secondHopIsTheExecutor() {
        // Chain head = the relay itself, second item = the agent process executing that turn.
        let ancestry = ProcessAncestry(chain: [ancestor(pid: 100), ancestor(pid: 200)])
        #expect(AncestryExecutor.resolve(ancestry)?.pid == 200)
    }

    @Test(arguments: ["relayOnly", "ancestorWithoutLaunchTime"])
    func unresolvedChainHasNoExecutor(scenario: String) {
        // The peer has exited (only the relay itself is left on the chain) / a hop has no launch time (cannot take part in identity comparison) → no record.
        let ancestry = scenario == "relayOnly"
            ? ProcessAncestry(chain: [ancestor(pid: 100)])
            : ProcessAncestry(chain: [ancestor(pid: 100), ancestor(pid: 200, launchTime: nil)])
        #expect(AncestryExecutor.resolve(ancestry) == nil)
    }
}
