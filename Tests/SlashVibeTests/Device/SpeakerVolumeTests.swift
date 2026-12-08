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

    /// The device applies gain linearly, so the slider position goes through the square law before it becomes basis points.
    @Test
    func deviceBasisPointsFollowTheSquareLaw() {
        #expect(SpeakerVolume.basisPoints(fromPosition: 0) == 0)
        #expect(SpeakerVolume.basisPoints(fromPosition: 0.25) == 625)
        #expect(SpeakerVolume.basisPoints(fromPosition: 0.5) == 2500)
        #expect(SpeakerVolume.basisPoints(fromPosition: 1) == 10000)
    }

    /// Display inverts the write conversion, so a device volume of 625 basis points shows the 25% slider position.
    @Test
    func positionFromDeviceBasisPointsInvertsTheSquareLaw() {
        #expect(SpeakerVolume.position(fromBasisPoints: 0) == 0)
        #expect(abs(SpeakerVolume.position(fromBasisPoints: 625) - 0.25) < 1e-9)
        #expect(abs(SpeakerVolume.position(fromBasisPoints: 2500) - 0.5) < 1e-9)
        #expect(SpeakerVolume.position(fromBasisPoints: 10000) == 1)
        #expect(SpeakerVolume.position(fromBasisPoints: 12000) == 1)
    }

    /// A write followed by a readback lands on the same slider position, so the slider does not jump after a confirmed write.
    @Test
    func deviceBasisPointsRoundTripThroughTheSlider() {
        for position in [0.0, 0.1, 0.25, 0.5, 0.75, 1.0] {
            let basisPoints = SpeakerVolume.basisPoints(fromPosition: position)
            #expect(abs(SpeakerVolume.position(fromBasisPoints: basisPoints) - position) < 0.01)
        }
    }
}
