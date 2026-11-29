import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp
import SlashVibeDomain

@Suite("VoicePageModel")
struct VoicePageModelTests {
    @Test
    @MainActor
    func refreshLoadsCapabilitiesForOptions() async {
        let model = VoicePageModel(
            usageStatsStore: TestUsageStatsStore(
                monthly: MonthlyUsageStats(voiceTotalDuration: 0)
            ),
            capabilitiesProvider: MockCapabilitiesProvider(
                capabilities: TestFixtures.speechCapabilities()
            ),
            speechSettings: makeIsolatedSpeechSettingsStore(),
            calendar: .current,
            clock: { Date() }
        )

        await model.refresh()

        let caps = TestFixtures.speechCapabilities()
        #expect(model.uiState.caps?.asrProviders.first?.models == caps.asrProviders.first?.models)
        #expect(model.uiState.caps?.polishProviders.first?.models == caps.polishProviders.first?.models)
    }

    @Test
    @MainActor
    func refreshClearsStoredSelectionsMissingFromCapabilities() async {
        let store = makeIsolatedSpeechSettingsStore()
        let caps = TestFixtures.speechCapabilities()
        // A delisted ASR model: not in caps → should be cleared (falling back to the backend default)
        store.setAsrModel("removed-asr-model")
        // A polish model still in caps: should be kept (reconciliation must not wrongly hit a valid selection)
        let validPolishModel = caps.polishProviders.first!.models.first!
        store.setPolishModel(validPolishModel)

        let model = VoicePageModel(
            usageStatsStore: TestUsageStatsStore(
                monthly: MonthlyUsageStats(voiceTotalDuration: 0)
            ),
            capabilitiesProvider: MockCapabilitiesProvider(
                capabilities: caps
            ),
            speechSettings: store,
            calendar: .current,
            clock: { Date() }
        )

        await model.refresh()

        #expect(store.asrModel == "")
        #expect(store.polishModel == validPolishModel)
    }

    @Test(arguments: [true, false])
    @MainActor
    func refreshingCapabilitiesPreservesContextPreferences(enabled: Bool) async {
        let store = makeIsolatedSpeechSettingsStore()
        store.setUseAXApplicationContext(enabled)
        store.setUseScreenOCRContext(enabled)
        let model = VoicePageModel(
            usageStatsStore: TestUsageStatsStore(monthly: MonthlyUsageStats(voiceTotalDuration: 0)),
            capabilitiesProvider: MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities()),
            speechSettings: store
        )

        await model.refresh()

        #expect(store.useAXApplicationContext == enabled)
        #expect(store.useScreenOCRContext == enabled)
    }

    /// An isolated UserDefaults suite, to avoid polluting .standard and other tests.
    @MainActor
    private func makeIsolatedSpeechSettingsStore() -> SpeechSettingsStore {
        let defaults = UserDefaults(suiteName: "VoicePageModelTests-\(UUID().uuidString)")!
        return SpeechSettingsStore(defaults: defaults)
    }
}

/// Usage duration formatting. Before asserting, pin the persisted language choice to English —
/// `AppLocale` gives the user's choice priority over the declared language, and when the host machine stores a Chinese choice,
/// not pinning would yield a Chinese string.
@Suite("VoiceUsageDurationFormatter")
struct VoiceUsageDurationFormattingTests {

    /// Executed while pinned; `AppLocale` gives the user's choice priority over the declared language, and without pinning it would produce a Chinese string from the host machine's persisted choice.
    private func pinnedEnglish<T>(_ body: () throws -> T) rethrows -> T {
        UserDefaults.standard.set("en", forKey: AppPreferenceKeys.Locale.selection)
        defer { UserDefaults.standard.removeObject(forKey: AppPreferenceKeys.Locale.selection) }
        return try body()
    }

    @Test(arguments: [(45 * 60, "45 min"), ((2 * 60 + 15) * 60, "2 hr 15 min")])
    func formatsMonthlyUsage(seconds: Int, expected: String) {
        let formatted = pinnedEnglish { VoiceUsageDurationFormatter.formatMonthlyUsage(duration: TimeInterval(seconds)) }
        #expect(formatted == expected)
    }
}
