import Foundation
@testable import SlashVibeApplication
@testable import SlashVibeInfrastructure
import SlashVibeDomain
import SlashVibeDeviceProtocols

final class MockPhysicalControlEventSource: PhysicalControlEventSource, @unchecked Sendable {
    let events: AsyncStream<PhysicalControlEvent>
    private let continuation: AsyncStream<PhysicalControlEvent>.Continuation

    init() {
        var capturedContinuation: AsyncStream<PhysicalControlEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation!
    }

    func send(_ event: PhysicalControlEvent) {
        continuation.yield(event)
    }
}

class MockAudioInputSource: AudioInputSource, @unchecked Sendable {
    let audioLevels: AsyncStream<AudioLevelSample>
    private let levelsContinuation: AsyncStream<AudioLevelSample>.Continuation
    var permissionStatus: AudioInputPermissionStatus = .granted
    var startError: Error?
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?

    init() {
        var capturedLevelsContinuation: AsyncStream<AudioLevelSample>.Continuation?
        self.audioLevels = AsyncStream { continuation in
            capturedLevelsContinuation = continuation
        }
        self.levelsContinuation = capturedLevelsContinuation!
    }

    func currentRecordPermissionStatus() -> AudioInputPermissionStatus {
        permissionStatus
    }

    func requestRecordPermission() async -> AudioInputPermissionStatus {
        permissionStatus
    }

    func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        startCallCount += 1
        if let startError {
            throw startError
        }

        return AsyncThrowingStream { continuation in
            self.continuation = continuation
        }
    }

    func emit(_ chunk: AudioChunk) {
        continuation?.yield(chunk)
    }

    func emit(level: AudioLevelSample) {
        levelsContinuation.yield(level)
    }

    func finish() {
        continuation?.finish()
    }

    func stopCapture() async {
        stopCallCount += 1
        continuation?.finish()
        continuation = nil
    }
}

final class MockRoutableAudioInputSource: MockAudioInputSource, RoutableAudioInputSource, @unchecked Sendable {
    private let onPrepare: (@Sendable (PhysicalControlSourceKind) -> Void)?
    private(set) var preparedSources: [PhysicalControlSourceKind] = []
    /// Whether capture is reported as open on the device microphone.
    var capturesFromDeviceMicrophone = false

    init(onPrepare: (@Sendable (PhysicalControlSourceKind) -> Void)? = nil) {
        self.onPrepare = onPrepare
        super.init()
    }

    func prepare(for source: PhysicalControlSourceKind) async {
        preparedSources.append(source)
        onPrepare?(source)
    }

    func isCapturingFromDeviceMicrophone() async -> Bool {
        capturesFromDeviceMicrophone
    }
}

final class MockTranscriptTargetCapturer: TranscriptTargetCapturePort, @unchecked Sendable {
    private let onCapture: (@Sendable () -> Void)?
    private(set) var captureCallCount = 0
    private(set) var clearCallCount = 0

    init(onCapture: (@Sendable () -> Void)? = nil) {
        self.onCapture = onCapture
    }

    func captureCurrentTarget() async {
        captureCallCount += 1
        onCapture?()
    }

    func clearCapturedTarget() async {
        clearCallCount += 1
    }
}

/// Test double that blocks in `captureCurrentTarget`, to stay stably in the preparing phase.
final class BlockingTranscriptTargetCapturer: TranscriptTargetCapturePort, @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var captureCallCount = 0
    private(set) var clearCallCount = 0

    func captureCurrentTarget() async {
        lock.withLock {
            captureCallCount += 1
        }

        await withCheckedContinuation { continuation in
            lock.withLock {
                waiters.append(continuation)
            }
        }
    }

    func clearCapturedTarget() async {
        lock.withLock {
            clearCallCount += 1
        }
        release()
    }

    func release() {
        let waiters = lock.withLock {
            let waiters = self.waiters
            self.waiters.removeAll()
            return waiters
        }
        waiters.forEach { $0.resume() }
    }
}

final class MockInvocationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func append(_ event: String) {
        lock.withLock {
            events.append(event)
        }
    }

    func snapshot() -> [String] {
        lock.withLock {
            events
        }
    }
}

/// SpeechSessionClient test double: the event stream is injectable, records send/finalize/close.
final class MockSpeechSessionClient: SpeechSessionClient, @unchecked Sendable {
    let events: AsyncStream<SpeechEvent>

    private let continuation: AsyncStream<SpeechEvent>.Continuation
    private(set) var sentPCM: [Data] = []
    private(set) var finalizeCallCount = 0
    private(set) var closeCallCount = 0
    private(set) var contextUpdates: [SceneContextPayload] = []
    private(set) var asrContexts: [[String]] = []
    var finalizeError: Error?
    /// Hang switch: finalize() does not return after bookkeeping (single-frame send simulation on a dead link); task cancellation throws.
    var finalizeHangs = false
    /// Hang switch: send(pcm:) hangs after bookkeeping (pump-drain simulation on a dead link); task cancellation throws.
    var sendHangs = false

    init() {
        var capturedContinuation: AsyncStream<SpeechEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation!
    }

    func send(pcm: Data) async throws {
        sentPCM.append(pcm)
        if sendHangs {
            try await Task.sleep(for: .seconds(3_600))
        }
    }

    func finalize() async throws {
        finalizeCallCount += 1
        if let finalizeError {
            throw finalizeError
        }
        if finalizeHangs {
            try await Task.sleep(for: .seconds(3_600))
        }
    }

    func close() async {
        closeCallCount += 1
        continuation.finish()
    }

    /// Session id injectable by tests (simulating the path the production client retains itself after opened is consumed by the handshake).
    var serverSessionIDToReport: String?

    func serverSessionID() async -> String? {
        serverSessionIDToReport
    }

    func replaceSceneContext(with context: SceneContextPayload) async throws {
        contextUpdates.append(context)
    }

    func sendASRContext(lines: [String]) async throws {
        asrContexts.append(lines)
    }

    func emit(_ event: SpeechEvent) {
        continuation.yield(event)
    }
}

/// SpeechSessionStarter test double: returns a preset client or throws, records the start request and the handshake budget.
final class MockSpeechSessionStarter: SpeechSessionStarter, @unchecked Sendable {
    let client: MockSpeechSessionClient
    var startError: Error?
    private(set) var startRequests: [SpeechSessionRequest] = []
    private(set) var handshakeTimeouts: [Duration] = []

    init(client: MockSpeechSessionClient = MockSpeechSessionClient(), startError: Error? = nil) {
        self.client = client
        self.startError = startError
    }

    func start(_ request: SpeechSessionRequest, handshakeTimeout: Duration) async throws -> any SpeechSessionClient {
        startRequests.append(request)
        handshakeTimeouts.append(handshakeTimeout)
        if let startError {
            throw startError
        }
        return client
    }
}

actor MockCapabilitiesProvider: SpeechCapabilitiesSource {
    var capabilities: SpeechCapabilities
    var error: Error?
    private(set) var loadCallCount = 0

    init(capabilities: SpeechCapabilities, error: Error? = nil) {
        self.capabilities = capabilities
        self.error = error
    }

    func load() async throws -> SpeechCapabilities {
        loadCallCount += 1
        if let error {
            throw error
        }
        return capabilities
    }

    func invalidate() async {
        // The mock has no cache, so invalidation is a no-op; kept to satisfy the protocol contract.
    }

    func setError(_ newValue: Error?) {
        error = newValue
    }
}

/// Network interface precheck double: always returns the injected verdict or error (notReady window).
final class MockNetworkInterfaceStatusSource: NetworkInterfaceStatusSource, @unchecked Sendable {
    var result: Result<NetworkInterfaceStatus, Error>

    init(result: Result<NetworkInterfaceStatus, Error> = .success(.satisfied)) {
        self.result = result
    }

    func currentStatus() async throws -> NetworkInterfaceStatus {
        try result.get()
    }
}

actor MockAuthTokenSource: AuthTokenSource {
    var token: String?
    var refreshError: Error?
    var localCredentialsPresent: Bool
    private(set) var refreshCallCount = 0

    init(token: String? = "mock-token", localCredentialsPresent: Bool = true) {
        self.token = token
        self.localCredentialsPresent = localCredentialsPresent
    }

    func currentToken() async throws -> String {
        guard let token else {
            throw NSError(domain: "MockAuthTokenProvider", code: 1)
        }
        return token
    }

    func hasLocalCredentials() async -> Bool {
        localCredentialsPresent
    }

    func refresh() async throws -> String {
        refreshCallCount += 1
        if let refreshError {
            throw refreshError
        }
        token = "refreshed-token"
        return token ?? ""
    }

    func refreshCount() async -> Int {
        refreshCallCount
    }
}

actor MockTranscriptPublisher: TranscriptPublishPort {
    private(set) var published: [String] = []
    var outcome: TranscriptDeliveryOutcome = .pasted
    var publishDelay: Duration?

    func publish(_ text: String) async -> TranscriptDeliveryOutcome {
        if let publishDelay {
            try? await Task.sleep(for: publishDelay)
        }
        published.append(text)
        return outcome
    }

    func setOutcome(_ outcome: TranscriptDeliveryOutcome) {
        self.outcome = outcome
    }

    func snapshot() -> [String] {
        published
    }
}

actor MockWindowSwitcher: WindowSwitchPort {
    private var directions: [WindowSwitchDirection] = []
    var outcome: WindowSwitchOutcome = .switchedWindow

    func switchWindow(direction: WindowSwitchDirection) async -> WindowSwitchOutcome {
        directions.append(direction)
        return outcome
    }

    func snapshot() -> [WindowSwitchDirection] {
        return directions
    }
}

final class MockReturnKeyPressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func press() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    func snapshot() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}


struct ImmediateSleepClock: SleepClock {
    func sleep(for duration: Duration) async throws {}
}

/// Manually advanced SleepClock: sleep suspends until the test explicitly advances.
/// Resumes in FIFO order, guaranteeing the determinism of latch(400ms) → maxSession → settle → recovery.
actor ManualSleepClock: SleepClock {
    private struct PendingSleep {
        let duration: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private var pending: [PendingSleep] = []
    private(set) var requestedDurations: [Duration] = []

    func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        requestedDurations.append(duration)
        try await withCheckedThrowingContinuation { continuation in
            pending.append(PendingSleep(duration: duration, continuation: continuation))
        }
    }

    func advanceFirst() {
        guard !pending.isEmpty else { return }
        pending.removeFirst().continuation.resume()
    }

    func advanceAll() {
        let sleeps = pending
        pending = []
        for sleep in sleeps {
            sleep.continuation.resume()
        }
    }

    /// Wakes only the first sleep of the specified duration: when several watchdogs with different budgets share the same clock,
    /// advance precisely by budget (advanceFirst goes by registration order and cannot express budget length).
    func advance(duration: Duration) {
        guard let index = pending.firstIndex(where: { $0.duration == duration }) else { return }
        pending.remove(at: index).continuation.resume()
    }
}

enum TestUsageStatsStoreError: Error {
    case failed
}

actor TestUsageStatsStore: UsageStatsStore {
    private(set) var voiceSessions: [(date: Date, duration: TimeInterval, wordCount: Int)] = []
    private var monthly: MonthlyUsageStats
    var shouldFail = false

    init(monthly: MonthlyUsageStats = MonthlyUsageStats(), shouldFail: Bool = false) {
        self.monthly = monthly
        self.shouldFail = shouldFail
    }

    func setShouldFail(_ value: Bool) {
        shouldFail = value
    }

    func recordVoiceSession(
        at date: Date,
        duration: TimeInterval,
        wordCount: Int
    ) async throws {
        if shouldFail { throw TestUsageStatsStoreError.failed }
        voiceSessions.append((date, duration, wordCount))
        monthly.voiceSessionCount += 1
        monthly.voiceTotalDuration += duration
        monthly.voiceTotalWords += wordCount
    }

    func addTokenUsage(
        provider: String,
        at date: Date,
        inputTokens: Int,
        outputTokens: Int,
        totalTokens: Int,
        promptCount: Int
    ) async throws {
        if shouldFail { throw TestUsageStatsStoreError.failed }
        monthly.tokenInputCount += inputTokens
        monthly.tokenOutputCount += outputTokens
        monthly.tokenTotalCount += totalTokens
        monthly.promptCount += promptCount
    }

    func monthlyStats(at: Date) async throws -> MonthlyUsageStats {
        if shouldFail { throw TestUsageStatsStoreError.failed }
        return monthly
    }
}

// MARK: - Voice chain harness

@MainActor
final class MockVoiceSessionRunnerDelegate: VoiceCaptureSessionRunnerDelegate {
    private(set) var snapshots: [VoiceSessionSnapshot] = []
    private(set) var completions: [VoiceSessionCompletion] = []
    var recordingSaved = true

    func captureRunnerDidCompleteFailure(_ completion: VoiceSessionCompletion) async -> Bool {
        captureRunnerDidComplete(completion)
        return recordingSaved
    }

    func captureRunnerDidPublish(_ snapshot: VoiceSessionSnapshot) {
        snapshots.append(snapshot)
    }

    func captureRunnerDidComplete(_ completion: VoiceSessionCompletion) {
        completions.append(completion)
    }

    var lastSnapshot: VoiceSessionSnapshot? { snapshots.last }
}

/// Dictation recording bypass test double: records the total appended bytes and finish/discard calls.
final class MockDictationAudioRecorder: DictationAudioRecorder, @unchecked Sendable {
    final class Session: DictationAudioRecordingSession, @unchecked Sendable {
        private let lock = NSLock()
        private var appendedByteCount = 0
        private var appendedChunkCount = 0
        private var didFinish = false
        private var didDiscard = false

        func append(_ pcmData: Data) {
            lock.withLock {
                appendedByteCount += pcmData.count
                appendedChunkCount += 1
            }
        }

        func finish(retention: DictationAudioRetention) async -> DictationAudioFile? {
            let byteCount = lock.withLock {
                didFinish = true
                return appendedByteCount
            }
            switch retention {
            case .full:
                guard byteCount > 0 else { return nil }
                return DictationAudioFile(
                    fileName: "mock-\(UUID().uuidString).wav",
                    byteCount: 44 + byteCount
                )
            case .headerShellOnly:
                return DictationAudioFile(
                    fileName: "mock-\(UUID().uuidString).wav",
                    byteCount: DictationAudioFile.wavHeaderByteCount
                )
            }
        }

        func discard() async {
            lock.withLock {
                didDiscard = true
            }
        }

        var appendedBytes: Int { lock.withLock { appendedByteCount } }
        var chunkCount: Int { lock.withLock { appendedChunkCount } }
        var finished: Bool { lock.withLock { didFinish } }
        var discarded: Bool { lock.withLock { didDiscard } }
    }

    private let lock = NSLock()
    private var startedSessionCountValue = 0
    private var startedSampleRatesValue: [Int] = []
    private var lastSessionValue: Session?

    func startRecording(sampleRate: Int) -> any DictationAudioRecordingSession {
        lock.withLock {
            startedSessionCountValue += 1
            startedSampleRatesValue.append(sampleRate)
        }
        let session = Session()
        lock.withLock { lastSessionValue = session }
        return session
    }

    var lastSession: Session? { lock.withLock { lastSessionValue } }
    var startedSampleRates: [Int] { lock.withLock { startedSampleRatesValue } }
}

/// Log capture test double: records (message, level) in arrival order, for asserting the shape of diagnostic logs.
final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(message: String, level: LogLevel)] = []

    var handler: @Sendable (String, LogLevel) -> Void {
        { message, level in
            self.record(message, level)
        }
    }

    private func record(_ message: String, _ level: LogLevel) {
        lock.withLock {
            entries.append((message, level))
        }
    }

    func all() -> [(message: String, level: LogLevel)] {
        lock.withLock { entries }
    }

    func messages() -> [String] {
        lock.withLock { entries.map(\.message) }
    }
}

@MainActor
func makeTestVoiceRunner(
    audioInputSource: any AudioInputSource = MockAudioInputSource(),
    starter: MockSpeechSessionStarter = MockSpeechSessionStarter(),
    capabilities: SpeechCapabilities = TestFixtures.speechCapabilities(),
    capabilitiesError: Error? = nil,
    publisher: MockTranscriptPublisher = MockTranscriptPublisher(),
    settings: VoiceInputSettings = VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000),
    hotWords: [String] = [],
    sceneClassifier: (any SceneClassifier)? = nil,
    sceneCapturer: (any SceneEnvironmentSource)? = nil,
    screenLineCapturer: (any HostScreenLineSource)? = nil,
    sleepClock: any SleepClock = ManualSleepClock(),
    minimumRecordingDuration: Duration = .milliseconds(500),
    asrContextFallbackBudget: Duration = .seconds(2),
    audioRecorder: (any DictationAudioRecorder)? = nil,
    networkInterfaceStatus: (any NetworkInterfaceStatusSource)? = nil,
    authTokenProvider: (any AuthTokenSource)? = nil,
    delegate: (any VoiceCaptureSessionRunnerDelegate)? = nil,
    logHandler: (@Sendable (String, LogLevel) -> Void)? = nil
) -> VoiceCaptureSessionRunner {
    VoiceCaptureSessionRunner(
        audioInputSource: audioInputSource,
        speechSessionStarter: starter,
        capabilitiesProvider: MockCapabilitiesProvider(capabilities: capabilities, error: capabilitiesError),
        transcriptPublisher: publisher,
        transcriptTargetCapturer: MockTranscriptTargetCapturer(),
        settingsProvider: { settings },
        hotWordsProvider: { hotWords },
        sceneEnvironmentCapturer: sceneCapturer,
        screenLineCapturer: screenLineCapturer,
        sceneClassifier: sceneClassifier ?? DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider()),
        sleepClock: sleepClock,
        minimumRecordingDuration: minimumRecordingDuration,
        asrContextFallbackBudget: asrContextFallbackBudget,
        logHandler: logHandler ?? { _, _ in },
        audioRecorder: audioRecorder,
        networkInterfaceStatus: networkInterfaceStatus,
        authTokenProvider: authTokenProvider,
        delegate: delegate
    )
}

@MainActor
func makeTestVoiceCoordinator(
    physicalControlSource: any PhysicalControlEventSource = MockPhysicalControlEventSource(),
    audioInputSource: any AudioInputSource = MockAudioInputSource(),
    starter: MockSpeechSessionStarter = MockSpeechSessionStarter(),
    capabilities: SpeechCapabilities = TestFixtures.speechCapabilities(),
    capabilitiesError: Error? = nil,
    publisher: MockTranscriptPublisher = MockTranscriptPublisher(),
    settings: VoiceInputSettings = VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000),
    sceneClassifier: (any SceneClassifier)? = nil,
    windowSwitcher: (any WindowSwitchPort)? = nil,
    returnKeyHandler: (@Sendable () -> Void)? = nil,
    undoTextInputHandler: (@Sendable () -> Void)? = nil,
    stopSessionHandler: @escaping @Sendable () -> Void = {},
    usageStats: TestUsageStatsStore = TestUsageStatsStore(),
    sleepClock: any SleepClock = ManualSleepClock(),
    minimumRecordingDuration: Duration = .milliseconds(500)
) -> VoiceSessionCoordinator {
    VoiceSessionCoordinator(
        physicalControlSource: physicalControlSource,
        audioInputSource: audioInputSource,
        speechSessionStarter: starter,
        capabilitiesProvider: MockCapabilitiesProvider(capabilities: capabilities, error: capabilitiesError),
        transcriptPublisher: publisher,
        transcriptTargetCapturer: MockTranscriptTargetCapturer(),
        settingsProvider: { settings },
        sceneClassifier: sceneClassifier ?? DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider()),
        windowSwitcher: windowSwitcher,
        returnKeyHandler: returnKeyHandler,
        undoTextInputHandler: undoTextInputHandler,
        stopSessionHandler: stopSessionHandler,
        usageStatsStore: usageStats,
        sleepClock: sleepClock,
        minimumRecordingDuration: minimumRecordingDuration
    )
}

/// Fixed-rule provider for tests: returns the injected rules (empty by default), no remote/cache.
/// Used as the default classifier of `makeTestVoiceRunner` / `makeTestVoiceCoordinator`.
struct FixedSceneRulesProvider: SceneRulesSource {
    let rules: SceneRules
    init(rules: SceneRules = SceneRules(
        recognizedApps: [], aiPatterns: [], emailPatterns: [], workImPatterns: [], personalChatPatterns: [], browserUrlReaders: []
    )) {
        self.rules = rules
    }
    func currentRules() async -> SceneRules { rules }
}

/// Source of speech recognition plugin launch parameters: always returns one fixed result.
struct MockSpeechPluginLaunchSource: SpeechPluginLaunchSource {
    let result: Result<SpeechPluginLaunch, SpeechPluginLaunchError>

    func launch(pluginID: String) async throws(SpeechPluginLaunchError) -> SpeechPluginLaunch {
        try result.get()
    }
}
