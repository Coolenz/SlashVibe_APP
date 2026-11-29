import AppKit
import Testing
@testable import SlashVibeInfrastructure

@Suite(.serialized)
@MainActor
struct FrontmostApplicationTrackerAXTests {
    @Test
    func permissionDenialDoesNotConsumePreactivation() {
        let tracker = FrontmostApplicationTracker()
        // Inject the request; do not access this virtual process's AX interface.
        let pid: pid_t = -1
        var requests = 0
        let request: (pid_t) -> AXError = { _ in
            requests += 1
            return .notImplemented
        }
        tracker.preactivateElectronAX(processIdentifier: pid, isTrusted: { false }, request: request)
        #expect(requests == 0)
        tracker.preactivateElectronAX(processIdentifier: pid, isTrusted: { true }, request: request)
        #expect(requests == 1)
        // NotImplemented may also have taken effect inside the target; requests already sent are still deduplicated per process.
        tracker.preactivateElectronAX(processIdentifier: pid, isTrusted: { true }, request: request)
        #expect(requests == 1)
    }
}
