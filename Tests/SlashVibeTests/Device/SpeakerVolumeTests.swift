import Foundation
import Testing
@testable import SlashVibeApp

/// Behavior surface of the speaker volume reader: a missing key takes the default position 25%, out-of-range stored values converge back to 0…1,
/// and gain is converted by a square law — the sink goes through `gain(from:)` on every submission on the output queue.
@Suite
struct SpeakerVolumeTests {
    /// The UI slider cannot write values outside 0…1; stored out-of-range values converge on the read side, consistent at both ends with
    /// the clamping fallback of UACSpeakerOutput.
    @Test
    func outOfRangeStoredPositionClampsIntoUnitInterval() {
        let ephemeral = makeEphemeralDefaults("SpeakerVolumeTests")
        defer { ephemeral.cleanup() }

        ephemeral.defaults.set(1.7, forKey: AppPreferenceKeys.DeviceSpeaker.volume)
        #expect(SpeakerVolume.position(from: ephemeral.defaults) == 1)

        ephemeral.defaults.set(-0.5, forKey: AppPreferenceKeys.DeviceSpeaker.volume)
        #expect(SpeakerVolume.position(from: ephemeral.defaults) == 0)
    }

    /// Square law: 50% position → 25% amplitude (about −12 dB); loudness perception roughly matches the slider travel.
    @Test
    func gainFollowsTheSquareLaw() {
        #expect(SpeakerVolume.gain(fromPosition: 0) == 0)
        #expect(SpeakerVolume.gain(fromPosition: 0.5) == 0.25)
        #expect(SpeakerVolume.gain(fromPosition: 1) == 1)
    }
}
