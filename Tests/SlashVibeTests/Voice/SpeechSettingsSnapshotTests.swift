import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp
import SlashVibeDomain

@Suite("SpeechSettingsSnapshot")
struct SpeechSettingsSnapshotTests {
    /// Persisted data lacking the context sub-switches / scenePolishEnabled keys: must decode with each default
    /// (on / on), instead of the whole decode failing and falling back to defaults (which would swallow the user's other settings).
    @Test
    func decodesLegacyDataWithoutContextKeys() throws {
        let legacyJSON = """
        {"polishEnabled":false,"speechLanguage":"en","sampleRate":48000,"asrModel":"","polishModel":""}
        """
        let snapshot = try JSONDecoder().decode(SpeechSettingsSnapshot.self, from: Data(legacyJSON.utf8))
        #expect(snapshot.polishEnabled == false)
        #expect(snapshot.speechLanguage == "en")
        #expect(snapshot.sampleRate == 48_000)
        #expect(snapshot.useAXApplicationContext == true)
        #expect(snapshot.useScreenOCRContext == true)
        #expect(snapshot.keepsTranscriptInClipboardHistory == false)
        #expect(snapshot.scenePolishEnabled == true)
        #expect(snapshot.voiceInputSettings.useAXApplicationContext == true)
        #expect(snapshot.voiceInputSettings.useScreenOCRContext == true)
        #expect(snapshot.voiceInputSettings.scenePolishEnabled == true)
    }

    /// Recognition pipeline: `plugin:<id>` reads back as is; a missing key or old values (removed adapter paths and platform protocols, an empty string stored by old open-source builds),
    /// and unrecognized values all go to the cloud.
    @Test(arguments: [
        (nil, SpeechEngine.slashVibeCloud),
        ("slashvibe-cloud", .slashVibeCloud),
        ("plugin:example.whisper-cpp", .plugin(id: "example.whisper-cpp")),
        ("", .slashVibeCloud),
        ("local-command", .slashVibeCloud),
        ("deepgram", .slashVibeCloud),
        ("plugin:", .slashVibeCloud),
    ] as [(String?, SpeechEngine)])
    func decodesSpeechEngineSelection(storedID: String?, expected: SpeechEngine) throws {
        let idField = storedID.map { #","speechEngineID":"\#($0)""# } ?? ""
        let json = #"{"polishEnabled":true,"speechLanguage":"en","sampleRate":16000"# + idField
            + #","customSpeechConfigs":{"local-command":{"address":"~/a.py","model":""}}}"#
        let snapshot = try JSONDecoder().decode(SpeechSettingsSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.speechEngine == expected)
        #expect(SpeechEngine(storedID: expected.storedID) == expected)
    }

    /// A recognition plugin's context switches are stored by plugin id, and all on if never set; they are merged into dictation settings only when that plugin is selected, and can only be turned off, not on.
    @Test
    func pluginContextSwitchesApplyOnlyToTheSelectedPlugin() throws {
        let narrowed = SpeechPluginContextSwitches(screenContext: false, screenOCR: true, hotwords: false)
        var snapshot = SpeechSettingsSnapshot(
            polishEnabled: false, speechLanguage: "", sampleRate: 16_000,
            useAXApplicationContext: true, useScreenOCRContext: false,
            speechEngineID: "plugin:a.asr", speechPluginContextSwitches: ["a.asr": narrowed])
        let reloaded = try JSONDecoder().decode(SpeechSettingsSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(reloaded.contextSwitches(pluginID: "a.asr") == narrowed)
        #expect(reloaded.contextSwitches(pluginID: "b.asr") == .unrestricted)

        #expect(snapshot.effectiveVoiceInputSettings.useAXApplicationContext == false)
        #expect(snapshot.effectiveVoiceInputSettings.useScreenOCRContext == false)
        #expect(snapshot.sendsHotWords == false)

        snapshot.speechEngineID = "plugin:b.asr"
        #expect(snapshot.effectiveVoiceInputSettings.useAXApplicationContext == true)
        #expect(snapshot.sendsHotWords == true)
    }

    @Test
    @MainActor
    func explicitlyDisabledContextSurvivesReload() throws {
        let suite = "SpeechSettingsSnapshotTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SpeechSettingsStore(defaults: defaults)
        #expect(store.useAXApplicationContext && store.useScreenOCRContext)
        store.setUseAXApplicationContext(false)
        store.setUseScreenOCRContext(false)
        let reloaded = SpeechSettingsStore(defaults: defaults)
        #expect(!reloaded.useAXApplicationContext)
        #expect(!reloaded.useScreenOCRContext)
    }

    @Test
    func voiceInputSettingsProjectStoredFields() {
        var snapshot = SpeechSettingsSnapshot.default

        // Empty language = auto-detect.
        snapshot.speechLanguage = ""
        #expect(snapshot.voiceInputSettings.language == nil)
        #expect(snapshot.voiceInputSettings.polishEnabled)
        #expect(snapshot.voiceInputSettings.sampleRate == 16_000)

        snapshot.speechLanguage = "zh"
        #expect(snapshot.voiceInputSettings.language == "zh")

        snapshot.asrModel = TestFixtures.Fake.asrModelName
        snapshot.polishModel = TestFixtures.Fake.polishModelName
        let settings = snapshot.voiceInputSettings
        #expect(settings.asrModel == TestFixtures.Fake.asrModelName)
        #expect(settings.polishModel == TestFixtures.Fake.polishModelName)

        snapshot.asrModel = " "
        #expect(snapshot.voiceInputSettings.asrModel == nil)
        #expect(snapshot.voiceInputSettings.polishModel == TestFixtures.Fake.polishModelName)
    }
}
