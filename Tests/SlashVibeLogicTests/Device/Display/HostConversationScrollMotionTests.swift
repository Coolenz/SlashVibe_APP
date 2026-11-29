import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApplication

@Suite
struct HostConversationScrollMotionTests {
    /// Contract: docs/modules/EmbeddedSystemIntegration/links/controller-input-interface.md "Input and Navigation via P4" —
    /// 480 px/s first, then after 1 second ramp linearly to 1920 px/s over 0.5 seconds; a direction change restarts from 480 px/s.
    @Test(arguments: [HostConversationScrollMotion.Direction.up, .down])
    func holdsAt480ThenRampsTo1920AndReversalStartsFresh(direction: HostConversationScrollMotion.Direction) {
        var motion = HostConversationScrollMotion()
        motion.begin(direction, now: 0)
        var cruise = 0
        var ceiling = 0
        for frame in 1...600 {
            let now = Double(frame) * 0.005
            let pixels = motion.advance(now: now)
            #expect(direction == .down ? pixels >= 0 : pixels <= 0)
            // 0.5–1.0 s is the constant 480 px/s segment; 2.0–2.5 s is already capped at 1920 px/s.
            if (101...200).contains(frame) { cruise += abs(pixels) }
            if (401...500).contains(frame) { ceiling += abs(pixels) }
        }
        #expect(abs(cruise - 240) <= 15)
        #expect(abs(ceiling - 960) <= 60)

        motion.begin(direction == .down ? .up : .down, now: 3)
        var reversedDistance = 0
        for frame in 1...50 {
            reversedDistance += abs(motion.advance(now: 3 + Double(frame) * 0.01))
        }
        // A direction change restarts from 480 px/s: about 240 pixels in 0.5 seconds, and the 4× acceleration is not inherited.
        #expect(reversedDistance >= 220 && reversedDistance <= 240)
    }
}
