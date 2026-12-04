import AppKit
import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeApplication
@testable import SlashVibeInfrastructure
@testable import SlashVibeApp

@Suite("VoiceFailureNoticeIntegration", .serialized)
@MainActor
struct VoiceFailureNoticeIntegrationTests {
    enum Scenario: String, CaseIterable, Sendable {
        case networkSaved, networkUnsaved, serviceSavedWithoutRetryEngine, serviceUnsaved
        case deviceSaved, deviceUnsaved, headerOnly, permissionDenied, noSpeech, expiredLogin, copyFailed

        var saveFails: Bool { [.networkUnsaved, .serviceUnsaved, .deviceUnsaved].contains(self) }
        var expectedKey: String {
            switch self {
            case .networkSaved: "voice.error.networkUnavailableSaved"
            case .networkUnsaved: "voice.error.networkUnavailable"
            case .serviceSavedWithoutRetryEngine: "voice.error.recordingSaved"
            case .serviceUnsaved: "voice.error.internal"
            case .deviceSaved: "voice.error.deviceDisconnectedSaved"
            case .deviceUnsaved, .headerOnly: "voice.error.deviceDisconnected"
            case .permissionDenied: "microphonePermissionRequired"
            case .noSpeech: "voice.error.noAudioInput"
            case .expiredLogin: "voice.error.requiresLogin"
            case .copyFailed: "voice.error.clipboardWriteFailed"
            }
        }
    }

    @Test(arguments: Scenario.allCases)
    func causeAndSavedResultReachActualPanel(scenario: Scenario) async throws {
        let savedLanguage = UserDefaults.standard.object(forKey: AppLocale.preferenceKey)
        UserDefaults.standard.set("zh-Hans", forKey: AppLocale.preferenceKey)
        defer { UserDefaults.standard.set(savedLanguage, forKey: AppLocale.preferenceKey) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("slashvibe-two-line-\(scenario.rawValue)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try AppSQLiteDatabase(databaseURL: directory.appendingPathComponent("records.sqlite"))
        let store = SQLiteDictationRecordStore(database: database, audioDirectoryURL: directory)
        let history = DictationHistoryCoordinator(store: store)
        try await history.load()
        if scenario.saveFails { try await database.execute("PRAGMA query_only=ON;") }
        let audio = MockAudioInputSource()
        if scenario == .permissionDenied { audio.permissionStatus = .denied }
        let serviceStartFails = scenario == .serviceSavedWithoutRetryEngine || scenario == .serviceUnsaved
        let networkFails = scenario == .networkSaved || scenario == .networkUnsaved
        let starter = MockSpeechSessionStarter(startError: serviceStartFails ? SpeechSessionStartError.connectionFailed : nil)
        let publisher = MockTranscriptPublisher()
        if scenario == .copyFailed { await publisher.setOutcome(.clipboardWriteFailed) }
        let logs = LogCapture()
        let coordinator = VoiceSessionCoordinator(
            physicalControlSource: MockPhysicalControlEventSource(), audioInputSource: audio, speechSessionStarter: starter,
            capabilitiesProvider: MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities(),
                error: networkFails ? URLError(.notConnectedToInternet) : nil),
            transcriptPublisher: publisher,
            settingsProvider: { VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000) },
            sceneClassifier: DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider()),
            logHandler: logs.handler, usageStatsStore: TestUsageStatsStore(),
            audioRecorder: WAVDictationAudioRecorder(directoryURL: directory), historyRecorder: history,
            sleepClock: ManualSleepClock(), minimumRecordingDuration: .zero
        )
        let existingWindows = Set(NSApp.windows.map { ObjectIdentifier($0) })
        let overlay = RecordingOverlayController(coordinator: coordinator)
        coordinator.start()
        defer {
            coordinator.stop()
            for window in NSApp.windows where !existingWindows.contains(ObjectIdentifier(window)) && window is NSPanel {
                window.orderOut(nil)
            }
            withExtendedLifetime(overlay) {}
        }
        var completion: VoiceSessionCompletion?
        let id = try coordinator.beginCapture(source: .screen, delivery: .focusedInput) { completion = $0 }
        if scenario != .permissionDenied {
            if networkFails || serviceStartFails {
                try await wait { logs.messages().contains { $0.contains("connection failure marked") } }
            } else {
                try await wait { coordinator.snapshot.state == .recording }
            }
            if scenario != .headerOnly {
                audio.emit(AudioChunk(data: Data(repeating: 0x33, count: 3_200), format: .deepgramLinear16, sequenceNumber: 0))
                try await Task.sleep(for: .milliseconds(30))
            }
            switch scenario {
            case .deviceSaved, .deviceUnsaved, .headerOnly:
                coordinator.interruptCapture(id: id)
            case .noSpeech:
                starter.client.emit(.error(code: "WS_NO_SPEECH", message: "no speech", fatal: true))
            case .expiredLogin:
                starter.client.emit(.error(code: "AUTH_TOKEN_EXPIRED", message: "expired", fatal: true))
                try await wait { logs.messages().contains { $0.contains("connection failure marked") } }
                coordinator.endCapture(id: id)
            case .copyFailed:
                coordinator.endCapture(id: id)
                try await wait { coordinator.snapshot.state == .finalizing }
                starter.client.emit(.final(text: "fixture transcription", secondPass: nil))
                starter.client.emit(.closed)
            default:
                coordinator.endCapture(id: id)
            }
        }
        try await wait { coordinator.snapshot.userMessage?.key == scenario.expectedKey }
        let expectsRecord = !scenario.saveFails && scenario != .permissionDenied
        if expectsRecord { try await wait { history.snapshot.records.count == 1 } }
        let records = try await store.latestRecords()
        #expect(records.count == (expectsRecord ? 1 : 0))
        if let record = records.first {
            #expect(await history.hasSavedRecording(record) == (scenario != .headerOnly))
            #expect(await !history.canRetryRecord(record))
        }
        if networkFails { #expect(completion?.failure == .networkUnavailable) }
        if serviceStartFails { #expect(completion?.failure == .connectionFailed) }
        if [.deviceSaved, .deviceUnsaved, .headerOnly, .copyFailed].contains(scenario) {
            #expect(completion?.failure == .internalError)
        }
        if scenario == .expiredLogin {
            #expect(completion?.failure == .server(code: "AUTH_TOKEN_EXPIRED", message: "expired"))
        }
        try await Task.sleep(for: .milliseconds(100))
        let panel = try #require(NSApp.windows.first {
            !existingWindows.contains(ObjectIdentifier($0)) && $0 is NSPanel && $0.isVisible
        })
        #expect(!panel.isKeyWindow)
        let content = try #require(panel.contentView)
        #expect(content.frame.height == 144)
        content.layoutSubtreeIfNeeded()
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("panel.png"))
        print("Two-line actual controller fixture: \(directory.path)")
    }

    private func wait(_ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
