import Foundation
import Testing
@testable import SlashVibeInfrastructure

/// Invariants of microphone downlink admission (the "stale means dropped" of plugin-link-v1"Audio channel · Delivery principles"):
/// at most 1 frame in flight, only the latest candidate is kept while in flight, and a replaced frame is not written out.
@Suite
struct PluginLinkMicAdmissionTests {
    @Test
    func keepsOnlyTheNewestCandidateWhileAFrameIsInFlight() {
        var admission = PluginLinkMicAdmission()
        #expect(admission.offer(Data([1])) == Data([1]))
        #expect(admission.offer(Data([2])) == nil)
        #expect(admission.offer(Data([3])) == nil)
        #expect(admission.replacedCount == 1)

        // After a write completes only the latest candidate is released; with no candidate, in-flight returns to zero and the next frame is written out on the spot.
        #expect(admission.writeFinished() == Data([3]))
        #expect(admission.writeFinished() == nil)
        #expect(admission.offer(Data([4])) == Data([4]))
    }
}
