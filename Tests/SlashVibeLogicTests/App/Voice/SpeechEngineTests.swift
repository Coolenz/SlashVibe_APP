import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

@Suite("SpeechEngine", .serialized)
@MainActor
struct SpeechEngineTests {
    private static let customSettings = VoiceInputSettings(
        polishEnabled: true, language: nil, sampleRate: 16_000,
        speechEngine: .plugin(id: "example.asr")
    )

    @Test
    func routerFollowsCurrentEngineSetting() async throws {
        let cloudStarter = MockSpeechSessionStarter()
        let pluginStarter = MockSpeechSessionStarter()
        let cloudCaps = MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities())
        let pluginCaps = MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities())
        let engine = LockedEngine(.slashVibeCloud)
        let routedPluginIDs = LockedStrings()
        let router = SpeechEngineRouter(
            cloud: SpeechEngineRoute(starter: cloudStarter, capabilities: cloudCaps),
            plugin: { id in
                routedPluginIDs.append(id)
                return SpeechEngineRoute(starter: pluginStarter, capabilities: pluginCaps)
            },
            engine: { engine.value }
        )
        let request = SpeechSessionRequest(model: "", sampleRate: 16_000)

        _ = try await router.load()
        _ = try await router.start(request, handshakeTimeout: .seconds(1))
        engine.value = .plugin(id: "example.asr")
        _ = try await router.start(request, handshakeTimeout: .seconds(1))

        #expect(await cloudCaps.loadCallCount == 1)
        #expect(cloudStarter.startRequests.count == 1)
        #expect(pluginStarter.startRequests.count == 1)
        #expect(routedPluginIDs.values == ["example.asr"])
    }

    /// The plugin switch can only turn off a context that is globally on, not turn on one that is globally off.
    @Test(arguments: [
        (true, true, SpeechPluginContextSwitches.unrestricted, true, true),
        (true, true, SpeechPluginContextSwitches(screenContext: false, screenOCR: true, hotwords: true), false, true),
        (false, false, SpeechPluginContextSwitches.unrestricted, false, false),
        (true, false, SpeechPluginContextSwitches(screenContext: true, screenOCR: false, hotwords: false), true, false),
    ])
    func pluginSwitchesOnlyNarrowGlobalContext(
        globalAX: Bool, globalOCR: Bool, switches: SpeechPluginContextSwitches, expectedAX: Bool, expectedOCR: Bool
    ) {
        let settings = VoiceInputSettings(
            polishEnabled: false, language: nil, sampleRate: 16_000,
            useAXApplicationContext: globalAX, useScreenOCRContext: globalOCR,
            speechEngine: .plugin(id: "example.asr")
        ).applying(switches)
        #expect(settings.useAXApplicationContext == expectedAX)
        #expect(settings.useScreenOCRContext == expectedOCR)
    }

    /// Login is only a cloud-side precondition: a speech recognition plugin that is not logged in can still start dictation.
    @Test
    func customEngineDoesNotRequireLogin() async throws {
        let auth = MockAuthTokenSource(token: nil, localCredentialsPresent: false)
        let audio = MockAudioInputSource()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            audioInputSource: audio,
            settings: Self.customSettings,
            authTokenProvider: auth,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)

        try await eventually { delegate.lastSnapshot?.state == .recording }
        #expect(audio.startCallCount == 1)
        await runner.cancel()
    }

    @Test(arguments: [
        (SpeechPluginErrorCode.unauthorized, "voice.error.customUnauthorized"),
        (SpeechPluginErrorCode.unreachable, "voice.error.customUnreachable"),
        (SpeechPluginErrorCode.networkUnavailable, "voice.error.networkUnavailable"),
        (SpeechPluginErrorCode.commandFailed, "voice.error.customCommandFailed"),
    ])
    func customFailureAfterKeyUpPointsAtWhatToFix(code: String, messageKey: String) async throws {
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, settings: Self.customSettings,
                                         minimumRecordingDuration: .zero, delegate: delegate)

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        starter.client.emit(.error(code: code, message: "HTTP", fatal: true))

        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == messageKey)
    }

    /// Failures that happen at press time: pointing to places the user can fix (re-enable the plugin, the adapter self-reports unconfigured).
    @Test(arguments: [
        (SpeechPluginErrorCode.notConfigured, "voice.error.customNotConfigured"),
        (SpeechPluginErrorCode.pluginUnavailable, "voice.error.customPluginUnavailable"),
    ])
    func startFailurePointsAtWhatToFix(code: String, messageKey: String) async throws {
        let starter = MockSpeechSessionStarter(
            startError: SpeechSessionStartError.server(code: code, message: "start")
        )
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, settings: Self.customSettings, delegate: delegate)

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .connecting }
        await runner.handleKeyUp()

        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == messageKey)
    }
}

private final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ value: String) { lock.withLock { storage.append(value) } }
    var values: [String] { lock.withLock { storage } }
}

private final class LockedEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: SpeechEngine

    init(_ engine: SpeechEngine) { self.engine = engine }

    var value: SpeechEngine {
        get { lock.withLock { engine } }
        set { lock.withLock { engine = newValue } }
    }
}

@MainActor
private func eventually(
    timeout: TimeInterval = 2,
    pollInterval: TimeInterval = 0.005,
    condition: @escaping () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try await Task.sleep(for: .seconds(pollInterval))
    }
    Issue.record("Condition not met before timeout")
}
