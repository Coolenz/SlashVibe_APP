import Testing
@testable import SlashVibeInfrastructure

@Suite
struct AVFoundationScreenSoundAssetPreparerTests {
    @Test
    func durationLimitsMapToWireByteLimits() {
        #expect(AVFoundationScreenSoundAssetPreparer.maximumPCMFrameCount(
            for: 5
        ) == 160_000)
        #expect(AVFoundationScreenSoundAssetPreparer.maximumPCMByteCount(
            for: 5
        ) == 320_000)
        #expect(AVFoundationScreenSoundAssetPreparer.maximumPCMByteCount(
            for: 3
        ) == 192_000)
    }

    @Test
    func fractionalOutputRoundsUpToTheNextFrame() {
        let oneFramePastFiveSeconds = 5 + (1 / 32_000.0)
        #expect(AVFoundationScreenSoundAssetPreparer.requiredPCMFrameCount(
            for: oneFramePastFiveSeconds
        ) == 160_001)
    }
}
