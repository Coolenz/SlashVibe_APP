import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
@testable import SlashVibeApplication

@Suite(.serialized)
@MainActor
struct DictationSourceCaptureTests {
    @Test(arguments: [true, false])
    func sourceIsFrozenAndIndependentOfPolish(polishEnabled: Bool) async throws {
        let capturer = SourceCaptureDouble()
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter,
            settings: VoiceInputSettings(polishEnabled: polishEnabled, language: nil, sampleRate: 16000, useAXApplicationContext: true),
            sceneClassifier: classifier(), sceneCapturer: capturer, minimumRecordingDuration: .zero, delegate: delegate)
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await capturer.changeApplication()
        await runner.handleKeyUp()
        try await eventually { delegate.lastSnapshot?.state == .finalizing }
        starter.client.emit(.final(text: "hello", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { !delegate.completions.isEmpty }
        let source = try #require(delegate.completions.last?.sourceContext)
        #expect(source.bundleIdentifier == "com.google.Chrome")
        #expect(source.appName == "Gmail")
        #expect(source.scene == .email)
        #expect(source.matchedBy == .url)
        #expect(await capturer.urlFlags == [true])
        if !polishEnabled { #expect(starter.startRequests.first?.sceneContext == nil) }
    }

    @Test
    func axDisabledKeepsNativeIdentityWithoutBrowserURL() async throws {
        let capturer = SourceCaptureDouble()
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter,
            settings: VoiceInputSettings(polishEnabled: false, language: nil, sampleRate: 16000, useAXApplicationContext: false),
            sceneClassifier: classifier(), sceneCapturer: capturer, minimumRecordingDuration: .zero, delegate: delegate)
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        try await eventually { delegate.lastSnapshot?.state == .finalizing }
        starter.client.emit(.final(text: "hello", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { !delegate.completions.isEmpty }
        let source = try #require(delegate.completions.last?.sourceContext)
        #expect(source.appName == "Google Chrome")
        #expect(source.scene == .other)
        #expect(source.matchedBy == .fallback)
        #expect(await capturer.urlFlags == [false])
    }

    @Test
    func cancelledCaptureCannotReplaceNextSessionSource() async throws {
        let capturer = DelayedSourceCaptureDouble()
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, sceneCapturer: capturer, minimumRecordingDuration: .zero, delegate: delegate)
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { await capturer.waiting }
        await runner.cancel()
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await capturer.releaseOldCapture()
        await runner.handleKeyUp()
        try await eventually { delegate.lastSnapshot?.state == .finalizing }
        starter.client.emit(.final(text: "hello", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { delegate.completions.count == 2 }
        #expect(delegate.completions[0].sourceContext == nil)
        #expect(delegate.completions[1].sourceContext?.bundleIdentifier == "com.example.new")
        #expect(delegate.completions[1].sourceContext?.appName == "New app")
        #expect(starter.startRequests.count == 1)
    }

    private func classifier() -> DefaultSceneClassifier {
        DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider(rules: SceneRules(
            recognizedApps: [RecognizedApp(appName: "Gmail", bundleIds: [], url: "mail.google.com")],
            aiPatterns: [], emailPatterns: ["mail.google.com"], workImPatterns: [], personalChatPatterns: [],
            browserUrlReaders: ["com.google.Chrome"])))
    }
}

actor SourceCaptureDouble: SceneEnvironmentSource {
    private var identity = AppIdentity(bundleId: "com.google.Chrome", url: "https://mail.google.com/mail/u/0/#inbox", displayName: "Google Chrome")
    private(set) var urlFlags: [Bool] = []
    func changeApplication() { identity = AppIdentity(bundleId: "com.example.editor", displayName: "Editor") }
    func captureAppIdentity(includeBrowserURL: Bool) async -> AppIdentity {
        urlFlags.append(includeBrowserURL)
        return AppIdentity(bundleId: identity.bundleId, url: includeBrowserURL ? identity.url : nil, displayName: identity.displayName)
    }
    func captureScreenContext() async -> HostScreenTextContext? { nil }
}

private enum SourceCaptureTestError: Error { case timedOut }

@MainActor
private func eventually(condition: @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw SourceCaptureTestError.timedOut
}

actor DelayedSourceCaptureDouble: SceneEnvironmentSource {
    private var oldContinuation: CheckedContinuation<AppIdentity, Never>?
    private var calls = 0
    var waiting: Bool { oldContinuation != nil }
    func captureAppIdentity(includeBrowserURL: Bool) async -> AppIdentity {
        calls += 1
        if calls > 1 { return AppIdentity(bundleId: "com.example.new", displayName: "New app") }
        return await withCheckedContinuation { oldContinuation = $0 }
    }
    func releaseOldCapture() {
        oldContinuation?.resume(returning: AppIdentity(bundleId: "com.example.old", displayName: "Old app"))
        oldContinuation = nil
    }
    func captureScreenContext() async -> HostScreenTextContext? { nil }
}
