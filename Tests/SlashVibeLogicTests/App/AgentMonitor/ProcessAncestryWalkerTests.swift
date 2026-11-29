import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Emitting-process ancestor chain capture (design/reduction.md "Pipeline and Observation"):
/// pure syscall chain walk, bounded depth, partial chains valid; unreadable start → nil.
@Suite struct ProcessAncestryWalkerTests {

    @Test
    func walksOwnProcessChain() {
        let walker = ProcessAncestryWalker()
        let ownPID = getpid()
        guard let ancestry = walker.walk(from: ownPID) else {
            Issue.record("expected own process chain to be readable")
            return
        }
        #expect(ancestry.chain.first?.pid == ownPID)
        #expect(ancestry.chain.count <= ProcessAncestry.maximumDepth)
        // Does not walk into launchd (pid 1); every hop has an executable name and a command line.
        #expect(ancestry.chain.allSatisfy { $0.pid > 1 })
        #expect(ancestry.chain.allSatisfy { !$0.executable.isEmpty })
        #expect(ancestry.chain.allSatisfy { !$0.command.isEmpty })
        // The start time is available from the kernel (same-user process).
        #expect(ancestry.chain.first?.launchTime != nil)
    }

    @Test
    func goneProcessReturnsNil() {
        // macOS pid cap 99999: 400_000 certainly does not exist.
        #expect(ProcessAncestryWalker().walk(from: 400_000) == nil)
    }
}
