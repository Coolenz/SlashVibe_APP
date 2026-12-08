import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing

/// Behavior surface of microphone stream replication and distribution (plugin-link-v1 "Audio channel"): subscription source of truth drives capture start/stop,
/// per-subscriber replication, accumulation into 20 ms frames, remainder not carried across subscription generations, no backlog of stale chunks when a commit is held up,
/// wrapping up by cause when capture fails to start or ends early, and the two sources each capturing separately. The in-flight admission of each connection is at
/// PluginLinkMicAdmissionTests.
@Suite(.serialized)
struct DeviceMicStreamFanoutTests {
    private enum StubError: Error {
        case startFailed
    }

    actor StubLinkServer: DevicePluginLinkServerPort {
        let controlEvents = AsyncStream<DevicePluginControlEvent>.makeStream().stream
        let frameEvents = AsyncStream<DevicePluginFrameEvent>.makeStream().stream
        let pageEvents = AsyncStream<DevicePluginPageEvent>.makeStream().stream
        let viewEvents = AsyncStream<DevicePluginViewEvent>.makeStream().stream
        let speakerPCMEvents = AsyncStream<DevicePluginSpeakerPCMEvent>.makeStream().stream
        let micEvents = AsyncStream<DeviceMicCommandEvent>.makeStream().stream
        private(set) var sentMicAudio: [(pluginID: String, pcm: Data)] = []

        func start() async throws(DevicePluginLinkServerError) -> UInt16 { 0 }
        func makeConnectionEventsStream() -> AsyncStream<DevicePluginConnectionEvent> {
            AsyncStream { _ in }
        }
        func admit(pluginID: String) async -> DevicePluginLinkEndpoint? {
            DevicePluginLinkEndpoint(webSocketURL: "ws://127.0.0.1:0/", token: "token-\(pluginID)")
        }
        func revoke(pluginID: String) {}
        func stop() {}
        func sendDisplayNotice(_ notice: DevicePluginDisplayNotice, to pluginID: String) {}
        func sendJoystickEvent(_ event: DevicePluginJoystickEvent, to pluginID: String) {}
        func sendKeyEvent(_ event: DevicePluginKeyEvent, to pluginID: String) {}
        func sendMicNotice(_ notice: DeviceMicNotice, to pluginID: String) {}
        func sendDisplayAvailable(to pluginID: String) {}
        func sendDisplayAvailableToAll() {}
        func sendShutdown(to pluginID: String) async -> Bool { false }
        func sendPageMessage(_ data: PluginValue, to pluginID: String) async {}
        func sendLanguageChanged(_ language: String, to pluginID: String) async {}
        func closeForProtocolViolation(pluginID: String, message: String) {}

        private var sendGates: [String: SendGate] = [:]

        func setSendGate(_ pluginID: String, gate: SendGate?) {
            sendGates[pluginID] = gate
        }

        /// The gate simulates a commit being held up by the connection service (actor busy): while held up, the pump stalls on this one commit.
        func sendMicAudio(_ pcm: Data, to pluginID: String) async {
            sentMicAudio.append((pluginID, pcm))
            if let gate = sendGates[pluginID] {
                await gate.wait()
            }
        }

        func micAudio(to pluginID: String) -> [Data] {
            sentMicAudio.filter { $0.pluginID == pluginID }.map(\.pcm)
        }
    }

    /// A controllable release gate: before open all waits are suspended, and after open all are released.
    final class SendGate: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func open() {
            let toResume = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                opened = true
                let waiters = self.waiters
                self.waiters = []
                return waiters
            }
            for waiter in toResume {
                waiter.resume()
            }
        }

        func wait() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let alreadyOpen = lock.withLock { () -> Bool in
                    if opened { return true }
                    waiters.append(continuation)
                    return false
                }
                if alreadyOpen {
                    continuation.resume()
                }
            }
        }
    }

    /// A controllable capture source: each startCapture returns a new stream and records the continuation, from which tests feed chunks, end capture, or make the start fail.
    private final class StubAudioInputSource: AudioInputSource, @unchecked Sendable {
        let audioLevels = AsyncStream<AudioLevelSample> { $0.finish() }
        private let lock = NSLock()
        private let startGate = SendGate()
        private var holdsStarts = false
        private var failsStarts = false
        private var starts = 0
        private var stops = 0
        private var continuations: [AsyncThrowingStream<AudioChunk, Error>.Continuation] = []

        var startCount: Int { lock.withLock { starts } }
        var stopCount: Int { lock.withLock { stops } }

        /// Subsequent starts all wait until `releaseStarts` before returning the stream.
        func holdStarts() {
            lock.withLock { holdsStarts = true }
        }

        func releaseStarts() {
            startGate.open()
        }

        func failStarts() {
            lock.withLock { failsStarts = true }
        }

        func allowStarts() {
            lock.withLock { failsStarts = false }
        }

        func currentRecordPermissionStatus() -> AudioInputPermissionStatus { .granted }
        func requestRecordPermission() async -> AudioInputPermissionStatus { .granted }

        func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
            lock.withLock { starts += 1 }
            if lock.withLock({ failsStarts }) {
                throw StubError.startFailed
            }
            if lock.withLock({ holdsStarts }) {
                await startGate.wait()
            }
            var captured: AsyncThrowingStream<AudioChunk, Error>.Continuation?
            let stream = AsyncThrowingStream<AudioChunk, Error> { captured = $0 }
            lock.withLock { continuations.append(captured!) }
            return stream
        }

        func stopCapture() async {
            lock.withLock { stops += 1 }
        }

        /// Feed one 16 kHz mono S16LE chunk into the most recent capture.
        func emit(_ data: Data) {
            let continuation = lock.withLock { continuations.last }
            continuation?.yield(AudioChunk(data: data, format: .deepgramLinear16, sequenceNumber: 0))
        }

        /// End the most recent capture's stream; `failure` nil is a silent end, otherwise it ends with the error.
        func endCapture(failure: Error? = nil) {
            let continuation = lock.withLock { continuations.popLast() }
            if let failure {
                continuation?.finish(throwing: failure)
            } else {
                continuation?.finish()
            }
        }
    }

    /// 16 kHz mono S16LE: a 20 ms frame is 640 B, and a 5 ms chunk is 160 B.
    private static func twentyMilliseconds(value: UInt8) -> Data {
        Data(repeating: value, count: 640)
    }

    private static func fiveMilliseconds(value: UInt8) -> Data {
        Data(repeating: value, count: 160)
    }

    /// One 20 ms downlink frame accumulated from four 5 ms uplink chunks.
    private static func aggregatedFrame(_ values: ClosedRange<UInt8>) -> Data {
        Data(values.flatMap { [UInt8](repeating: $0, count: 160) })
    }

    private func makeFanout(
        micAccess: DeviceMicAccessCoordinator,
        server: StubLinkServer,
        source: StubAudioInputSource,
        origin: DeviceMicOrigin = .deviceMic
    ) -> DeviceMicStreamFanout {
        DeviceMicStreamFanout(
            origin: origin,
            micAccess: micAccess,
            linkServer: server,
            audioInputSource: source)
    }

    @Test
    func pluginSubscriptionStartsCaptureAndDeliversCopies() async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source)
        await fanout.start()

        // Capture does not start with no subscribers.
        // wait-exempt: a quiet period: capture does not start with no subscribers for 50 ms.
        for _ in 0..<50 where source.startCount == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(source.startCount == 0)

        await micAccess.subscribe("plug.a", origin: .deviceMic)
        try #require(await eventuallyHolds { source.startCount == 1 })

        source.emit(Self.twentyMilliseconds(value: 1))
        await eventuallyHolds { await !server.micAudio(to: "plug.a").isEmpty }
        #expect(await server.micAudio(to: "plug.a") == [Self.twentyMilliseconds(value: 1)])
        await micAccess.endAll(origin: .deviceMic, reason: .deviceUnavailable)
    }

    @Test
    func secondSubscriberGetsSameStreamWithoutSecondCapture() async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source)
        await fanout.start()

        await micAccess.subscribe("plug.a", origin: .deviceMic)
        await micAccess.subscribe("plug.b", origin: .deviceMic)
        try #require(await eventuallyHolds { source.startCount == 1 })

        source.emit(Self.twentyMilliseconds(value: 1))
        await eventuallyHolds { await !server.micAudio(to: "plug.b").isEmpty }
        let toA = await server.micAudio(to: "plug.a")
        let toB = await server.micAudio(to: "plug.b")
        #expect(toA == toB)
        #expect(source.startCount == 1)
        await micAccess.endAll(origin: .deviceMic, reason: .deviceUnavailable)
    }

    @Test
    func terminationStopsCaptureAndStopsDelivery() async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source)
        await fanout.start()

        await micAccess.subscribe("plug.a", origin: .deviceMic)
        try #require(await eventuallyHolds { source.startCount == 1 })
        source.emit(Self.twentyMilliseconds(value: 1))
        try #require(await eventuallyHolds { await !server.micAudio(to: "plug.a").isEmpty })
        let deliveredBeforeStop = await server.micAudio(to: "plug.a").count

        // Device-disconnect termination: the list is emptied → capture stops; later audio is no longer delivered.
        await micAccess.endAll(origin: .deviceMic, reason: .deviceUnavailable)
        try #require(await eventuallyHolds { source.stopCount == 1 })
        source.emit(Self.twentyMilliseconds(value: 2))
        try await Task.sleep(for: .milliseconds(50))
        let deliveredAfterStop = await server.micAudio(to: "plug.a").count
        #expect(deliveredAfterStop == deliveredBeforeStop)
    }

    @Test
    func backlogBehindASlowSubmitIsConflatedToTheNewestFrame() async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source)
        await fanout.start()

        await micAccess.subscribe("plug.a", origin: .deviceMic)
        try #require(await eventuallyHolds { source.startCount == 1 })

        let gate = SendGate()
        await server.setSendGate("plug.a", gate: gate)
        // The three 20 ms chunks are distinguishable (first byte 1/2/3); the interval between chunks gives the pump a consumption window.
        for value: UInt8 in 1...3 {
            source.emit(Self.twentyMilliseconds(value: value))
            try await Task.sleep(for: .milliseconds(50))
        }
        // Chunks arriving while the commit is held up do not back up.
        try #require(await eventuallyHolds { await server.micAudio(to: "plug.a").count == 1 })

        // After release only the latest chunk is caught up: in-flight 1 + merge slot 1, and stale ones are dropped.
        gate.open()
        await eventuallyHolds { await server.micAudio(to: "plug.a").count == 2 }
        let delivered = await server.micAudio(to: "plug.a")
        #expect(delivered.map { $0.first } == [1, 3])
        await micAccess.endAll(origin: .deviceMic, reason: .deviceUnavailable)
    }

    @Test
    func upstreamBlocksAreAggregatedInto20MillisecondFrames() async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source)
        await fanout.start()

        await micAccess.subscribe("plug.a", origin: .deviceMic)
        try #require(await eventuallyHolds { source.startCount == 1 })

        // Uplink in 5 ms chunks: nothing is sent below 20 ms.
        for value: UInt8 in 1...3 {
            source.emit(Self.fiveMilliseconds(value: value))
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await server.micAudio(to: "plug.a").isEmpty)

        // The fourth chunk fills 20 ms: exactly one 640 B downlink frame, with the four segments concatenated in order.
        source.emit(Self.fiveMilliseconds(value: 4))
        await eventuallyHolds { await server.micAudio(to: "plug.a").count == 1 }
        #expect(await server.micAudio(to: "plug.a") == [Self.aggregatedFrame(1...4)])
        await micAccess.endAll(origin: .deviceMic, reason: .deviceUnavailable)
    }

    @Test
    func newSubscriberDoesNotReceiveAudioFromBeforeItsSubscription() async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source)
        await fanout.start()

        await micAccess.subscribe("plug.a", origin: .deviceMic)
        try #require(await eventuallyHolds { source.startCount == 1 })
        // The previous subscriber unsubscribes after leaving a 15 ms remainder.
        for value: UInt8 in 1...3 {
            source.emit(Self.fiveMilliseconds(value: value))
            try await Task.sleep(for: .milliseconds(20))
        }
        await micAccess.unsubscribe("plug.a")
        try #require(await eventuallyHolds { source.stopCount == 1 })

        await micAccess.subscribe("plug.b", origin: .deviceMic)
        try #require(await eventuallyHolds { source.startCount == 2 })
        for value: UInt8 in 5...8 {
            source.emit(Self.fiveMilliseconds(value: value))
            try await Task.sleep(for: .milliseconds(20))
        }
        // The new subscriber's first frame contains only audio after it subscribed.
        await eventuallyHolds { await server.micAudio(to: "plug.b").count == 1 }
        #expect(await server.micAudio(to: "plug.b") == [Self.aggregatedFrame(5...8)])
        await micAccess.endAll(origin: .deviceMic, reason: .deviceUnavailable)
    }

    /// Capture ends while subscribers remain: interruption by an audio configuration change reports interrupted, and the others end with that source's unavailable value;
    /// after termination, the plugin resubscribing starts capture again.
    @Test(arguments: [
        (DeviceMicOrigin.deviceMic, nil as Error?, DeviceMicReason.deviceUnavailable),
        (DeviceMicOrigin.systemMic, nil as Error?, DeviceMicReason.inputUnavailable),
        (
            DeviceMicOrigin.deviceMic, AudioInputCaptureError.interruptedByConfigurationChange as Error?,
            DeviceMicReason.interrupted
        ),
        (
            DeviceMicOrigin.systemMic, AudioInputCaptureError.interruptedByConfigurationChange as Error?,
            DeviceMicReason.interrupted
        ),
    ])
    func captureStreamEndingWhileSubscribedEndsAccessWithItsReason(
        origin: DeviceMicOrigin, failure: Error?, reason: DeviceMicReason
    ) async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source, origin: origin)
        await fanout.start()
        var terminations = await micAccess.makeTerminationStream().makeAsyncIterator()

        await micAccess.subscribe("plug.a", origin: origin)
        try #require(await eventuallyHolds { source.startCount == 1 })

        source.endCapture(failure: failure)
        try #require(await eventuallyHolds { source.stopCount == 1 })
        #expect(await terminations.next() == DeviceMicTermination(pluginID: "plug.a", reason: reason))

        await micAccess.subscribe("plug.a", origin: origin)
        try #require(await eventuallyHolds { source.startCount == 2 })
        source.emit(Self.twentyMilliseconds(value: 1))
        await eventuallyHolds { await server.micAudio(to: "plug.a").count == 1 }
        await micAccess.endAll(origin: origin, reason: reason)
    }

    /// A start failure must not leave a subscription that is "subscribed but has no audio": it terminates as source unavailable, and resubscribing is the retry.
    @Test
    func captureStartFailureEndsAccessAndResubscribeRestartsCapture() async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        source.failStarts()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source, origin: .systemMic)
        await fanout.start()
        var terminations = await micAccess.makeTerminationStream().makeAsyncIterator()

        await micAccess.subscribe("plug.a", origin: .systemMic)
        try #require(await eventuallyHolds { source.stopCount == 1 })
        #expect(await terminations.next()
            == DeviceMicTermination(pluginID: "plug.a", reason: .inputUnavailable))

        source.allowStarts()
        await micAccess.subscribe("plug.a", origin: .systemMic)
        try #require(await eventuallyHolds { source.startCount == 2 })
        source.emit(Self.twentyMilliseconds(value: 1))
        await eventuallyHolds { await server.micAudio(to: "plug.a").count == 1 }
        await micAccess.endAll(origin: .systemMic, reason: .inputUnavailable)
    }

    /// The two sources each capture and each distribute: a plugin subscribed to the other source does not start this source's capture and does not receive this source's audio.
    @Test
    func eachOriginCapturesAndDeliversOnItsOwnSource() async throws {
        let server = StubLinkServer()
        let deviceSource = StubAudioInputSource()
        let systemSource = StubAudioInputSource()
        let micAccess = DeviceMicAccessCoordinator()
        let deviceFanout = makeFanout(micAccess: micAccess, server: server, source: deviceSource, origin: .deviceMic)
        let systemFanout = makeFanout(micAccess: micAccess, server: server, source: systemSource, origin: .systemMic)
        await deviceFanout.start()
        await systemFanout.start()

        await micAccess.subscribe("plug.a", origin: .deviceMic)
        try #require(await eventuallyHolds { deviceSource.startCount == 1 })
        // wait-exempt: a quiet period: subscribing to deviceMic does not start systemMic capture for 50 ms.
        for _ in 0..<50 where systemSource.startCount == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(systemSource.startCount == 0)

        await micAccess.subscribe("plug.b", origin: .systemMic)
        try #require(await eventuallyHolds { systemSource.startCount == 1 })
        deviceSource.emit(Self.twentyMilliseconds(value: 1))
        systemSource.emit(Self.twentyMilliseconds(value: 2))
        await eventuallyHolds { await server.micAudio(to: "plug.a").count == 1 }
        await eventuallyHolds { await server.micAudio(to: "plug.b").count == 1 }
        #expect(await server.micAudio(to: "plug.a") == [Self.twentyMilliseconds(value: 1)])
        #expect(await server.micAudio(to: "plug.b") == [Self.twentyMilliseconds(value: 2)])
        #expect(deviceSource.startCount == 1)

        await micAccess.endAll(origin: .deviceMic, reason: .deviceUnavailable)
        await micAccess.endAll(origin: .systemMic, reason: .inputUnavailable)
    }

    @Test
    func subscriberLeavingDuringCaptureStartStopsTheCapture() async throws {
        let server = StubLinkServer()
        let source = StubAudioInputSource()
        source.holdStarts()
        let micAccess = DeviceMicAccessCoordinator()
        let fanout = makeFanout(micAccess: micAccess, server: server, source: source)
        await fanout.start()

        await micAccess.subscribe("plug.a", origin: .deviceMic)
        // A subscriber unsubscribes while the start has been requested and is still stuck on the release gate.
        try #require(await eventuallyHolds { source.startCount == 1 })
        await micAccess.unsubscribe("plug.a")

        // The empty-list snapshot is handled after the start returns: capture stops right away, leaving no capture without subscribers.
        source.releaseStarts()
        try #require(await eventuallyHolds { source.stopCount == 1 })
        source.emit(Self.twentyMilliseconds(value: 1))
        // wait-exempt: a quiet period: audio emitted after capture stops is not delivered for 50 ms.
        for _ in 0..<50 {
            if !(await server.micAudio(to: "plug.a").isEmpty) { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await server.micAudio(to: "plug.a").isEmpty)
    }
}
