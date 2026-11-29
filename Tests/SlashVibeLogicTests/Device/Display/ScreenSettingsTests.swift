import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct ScreenSettingsTests {
    @Test
    func startupPresetsExposeOnlyCurrentProductChoices() {
        #expect(ScreenStartupPreset.allCases == [.ps5, .mac])
        #expect(ScreenSettingsValues.wireDefaults.startupPreset == .ps5)
    }

    @Test
    func soundSlotsExposeWireByteLimitsFromOneFormatContract() {
        #expect(ScreenSoundAssetFormat.sampleRateHz == 32_000)
        #expect(ScreenSoundAssetFormat.channelCount == 1)
        #expect(ScreenSoundAssetFormat.bitsPerSample == 16)
        #expect(ScreenSoundSlot.startup.maximumPCMByteCount == 320_000)
        #expect(ScreenSoundSlot.attention.maximumPCMByteCount == 192_000)
        #expect(ScreenSoundSlot.ready.maximumPCMByteCount == 192_000)
        #expect(ScreenSoundSlot.error.maximumPCMByteCount == 192_000)
    }

    @Test(arguments: [
        ("ps5", ScreenStartupPreset.ps5),
        ("mac", .mac),
        ("rise", .ps5),
        ("signal", .mac),
        ("bloom", .ps5),
    ])
    func decodesCurrentAndHistoricalPersistedValues(
        persistedValue: String,
        expected: ScreenStartupPreset
    ) throws {
        let data = try #require("\"\(persistedValue)\"".data(using: .utf8))
        #expect(try JSONDecoder().decode(
            ScreenStartupPreset.self,
            from: data
        ) == expected)
    }

    @Test(arguments: [
        (ScreenStartupPreset.ps5, "\"ps5\""),
        (.mac, "\"mac\""),
    ])
    func encodesOnlyCurrentPersistedValues(
        preset: ScreenStartupPreset,
        expectedJSON: String
    ) throws {
        #expect(try JSONEncoder().encode(preset) == Data(expectedJSON.utf8))
    }

    @Test
    func rejectsUnknownPersistedValue() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(
                ScreenStartupPreset.self,
                from: Data("\"future\"".utf8)
            )
        }
    }
}
