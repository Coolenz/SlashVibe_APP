import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Behavior surface of the speaker exit (the host side of the plugin-link-v1 "speaker channel"): start only on the first block, cut into 20 ms
/// blocks with the remainder carried across submissions, drop and count new blocks when the buffer is full, release output only after idling once drained, stop when the session ends,
/// drop when output cannot start, end the round when the engine stops due to a configuration change, and volume scales only later submissions. The driver is a
/// double: it accumulates the scheduled blocks, block completion callbacks are triggered by the test, and whether the engine is running and configuration-change notifications
/// are set by the test.
@Suite(.serialized)
struct UACSpeakerOutputTests {
    /// 20 ms: one block of 32 kHz mono linear16.
    private static let blockByteCount = 1_280

    private final class StubDriver: UACSpeakerOutput.Driver, @unchecked Sendable {
        struct Unfinished {
            let byteCount: Int
            let completion: @Sendable (Int) -> Void
        }

        private let lock = NSLock()
        /// Blocks scheduled so far; unplayed blocks are tracked separately, and finishing playback does not clear the accumulation.
        private var scheduled: [Data] = []
        private var unfinished: [Unfinished] = []
        private var starts = 0
        private var stops = 0
        private var running = false
        private var failsStarts = false
        private var configurationChangeHandler: (@Sendable () -> Void)?

        var startCount: Int { lock.withLock { starts } }
        var stopCount: Int { lock.withLock { stops } }
        var scheduledBlocks: [Data] { lock.withLock { scheduled } }
        var isOutputRunning: Bool { lock.withLock { running } }

        func setFailsStarts(_ value: Bool) {
            lock.withLock { failsStarts = value }
        }

        /// Simulates the engine stopping by itself.
        func setRunning(_ value: Bool) {
            lock.withLock { running = value }
        }

        func setEngineConfigurationChangeHandler(_ handler: @escaping @Sendable () -> Void) {
            lock.withLock { configurationChangeHandler = handler }
        }

        /// Delivers one configuration-change notification.
        func emitConfigurationChange() {
            lock.withLock { configurationChangeHandler }?()
        }

        func start() throws {
            let fails = lock.withLock { () -> Bool in
                starts += 1
                return failsStarts
            }
            if fails { throw UACSpeakerOutputError.outputUnavailable }
            lock.withLock { running = true }
        }

        func schedule(_ block: Data, completion: @escaping @Sendable (Int) -> Void) {
            lock.withLock {
                scheduled.append(block)
                unfinished.append(Unfinished(byteCount: block.count, completion: completion))
            }
        }

        func stop() {
            lock.withLock {
                stops += 1
                running = false
            }
        }

        /// All scheduled blocks have finished playing.
        func finishAll() {
            let finished = lock.withLock { () -> [Unfinished] in
                let pending = unfinished
                unfinished = []
                return pending
            }
            for item in finished {
                item.completion(item.byteCount)
            }
        }
    }

    /// Mutable volume read by `volumeProvider`: simulates the user adjusting volume midway through a submission.
    private final class VolumeProvider: @unchecked Sendable {
        private let lock = NSLock()
        private var volume = 1.0

        func set(_ value: Double) {
            lock.withLock { volume = value }
        }

        var current: Double {
            lock.withLock { volume }
        }
    }

    /// linear16 (little-endian) samples ↔ PCM bytes.
    private static func pcm(from samples: [Int16]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            data.append(UInt8(truncatingIfNeeded: sample))
            data.append(UInt8(truncatingIfNeeded: sample >> 8))
        }
        return data
    }

    private static func samples(of data: Data) -> [Int16] {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count - 1, by: 2).map {
            Int16(bitPattern: (UInt16(bytes[$0 + 1]) << 8) | UInt16(bytes[$0]))
        }
    }

    private func makeOutput(
        driver: StubDriver,
        maximumQueuedBytes: Int = 10 * 32_000 * 2,
        idleRelease: TimeInterval = 60,
        volume: Double = 1
    ) -> UACSpeakerOutput {
        UACSpeakerOutput(
            driver: driver,
            configuration: UACSpeakerOutput.Configuration(
                maximumQueuedBytes: maximumQueuedBytes, idleRelease: idleRelease),
            volumeProvider: { volume })
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @escaping @Sendable () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("condition not met within \(timeout)s")
    }

    @Test(.bug(id: "speaker-uses-host-gain-with-unconfirmed-route"))
    func unconfirmedOutputDoesNotPlayPCM() async throws {
        let driver = StubDriver()
        let output = UACSpeakerOutput(driver: driver, hostGainForOutput: { _ in nil })

        await output.submitSpeakerPCM(Data(repeating: 1, count: Self.blockByteCount))
        try await waitUntil { driver.stopCount == 1 }
        #expect(driver.scheduledBlocks.isEmpty)
    }

    @Test
    func firstPCMStartsTheOutputAndCuts20MillisecondBlocks() async throws {
        let driver = StubDriver()
        let output = makeOutput(driver: driver)

        // Two whole blocks plus a 600-byte remainder.
        await output.submitSpeakerPCM(Data(repeating: 1, count: Self.blockByteCount * 2 + 600))
        try await waitUntil { driver.scheduledBlocks.count == 2 }
        #expect(driver.startCount == 1)

        // The remainder is kept across submissions: the 680 bytes of the third submission combine with the 600 bytes from the previous round into the third block.
        await output.submitSpeakerPCM(Data(repeating: 2, count: 680))
        try await waitUntil { driver.scheduledBlocks.count == 3 }
        let third = driver.scheduledBlocks[2]
        #expect(third.count == Self.blockByteCount)
        #expect(third.prefix(600) == Data(repeating: 1, count: 600))
        #expect(third.suffix(680) == Data(repeating: 2, count: 680))
        #expect(driver.startCount == 1)
        await output.stopSpeaker()
    }

    @Test
    func bufferFullDropsNewBlocksUntilQueuedAudioPlays() async throws {
        let driver = StubDriver()
        // The buffer holds only two blocks.
        let output = makeOutput(driver: driver, maximumQueuedBytes: Self.blockByteCount * 2)
        let block = Data(repeating: 1, count: Self.blockByteCount)

        await output.submitSpeakerPCM(block + block)
        try await waitUntil { driver.scheduledBlocks.count == 2 }
        await output.submitSpeakerPCM(block)
        try await waitUntil { output.statistics.droppedBlocks == 1 }
        #expect(driver.scheduledBlocks.count == 2)

        // After queued audio finishes playing and frees buffer space, new blocks are accepted again.
        driver.finishAll()
        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 3 }
        await output.stopSpeaker()
    }

    @Test
    func stopDropsQueuedAudioAndTheNextPCMStartsAFreshOutput() async throws {
        let driver = StubDriver()
        let output = makeOutput(driver: driver)
        let block = Data(repeating: 1, count: Self.blockByteCount)

        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 1 }
        await output.stopSpeaker()
        try await waitUntil { driver.stopCount == 1 }

        // A completion callback arriving late for blocks scheduled before the stop does not count: unplayed audio was discarded with the stop.
        driver.finishAll()
        #expect(output.statistics == UACSpeakerOutput.Statistics())

        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 2 }
        #expect(driver.startCount == 2)
        driver.finishAll()
        try await waitUntil { output.statistics.playedBytes == Self.blockByteCount }
        await output.stopSpeaker()
        try await waitUntil { driver.stopCount == 2 }
    }

    @Test
    func outputIsReleasedOnlyAfterTheQueueStaysEmpty() async throws {
        let driver = StubDriver()
        let output = makeOutput(driver: driver, idleRelease: 0.05)
        let block = Data(repeating: 1, count: Self.blockByteCount)

        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 1 }
        driver.finishAll()

        // More audio arrives within the idle window after draining: the same output keeps being used.
        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 2 }
        #expect(driver.startCount == 1)

        // No new audio after this drain: output is released and the speaker is returned to the device.
        driver.finishAll()
        try await waitUntil { driver.stopCount == 1 }
        #expect(driver.startCount == 1)
    }

    @Test
    func pcmIsDroppedWhileOutputCannotStart() async throws {
        let driver = StubDriver()
        driver.setFailsStarts(true)
        let output = makeOutput(driver: driver)
        let block = Data(repeating: 1, count: Self.blockByteCount)

        // Start failed: the PCM is dropped, and every submission retries the start once.
        for _ in 0..<3 {
            await output.submitSpeakerPCM(block)
        }
        try await waitUntil { output.statistics.failedStarts == 3 }
        #expect(driver.scheduledBlocks.isEmpty)

        driver.setFailsStarts(false)
        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 1 }
        await output.stopSpeaker()
    }

    @Test
    func configurationChangeNotificationsDoNotEndAHealthyOutput() async throws {
        let driver = StubDriver()
        let output = makeOutput(driver: driver)
        let block = Data(repeating: 1, count: Self.blockByteCount)

        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 1 }

        // Notification that the engine is still running (one arrives after every start following a rebind): output continues as usual, and queued blocks are counted as usual when they finish.
        driver.emitConfigurationChange()
        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 2 }
        #expect(driver.startCount == 1)
        #expect(driver.stopCount == 0)
        driver.finishAll()
        try await waitUntil { output.statistics.playedBytes == Self.blockByteCount * 2 }
        await output.stopSpeaker()

        // A notification arriving after output stopped no longer triggers a finish; this block starts with the new output.
        let stoppedDriver = StubDriver()
        let stoppedOutput = makeOutput(driver: stoppedDriver)
        let stoppedBlock = Data(repeating: 1, count: Self.blockByteCount)
        await stoppedOutput.submitSpeakerPCM(stoppedBlock)
        try await waitUntil { stoppedDriver.scheduledBlocks.count == 1 }
        await stoppedOutput.stopSpeaker()
        try await waitUntil { stoppedDriver.stopCount == 1 }
        stoppedDriver.emitConfigurationChange()
        await stoppedOutput.submitSpeakerPCM(stoppedBlock)
        try await waitUntil { stoppedDriver.startCount == 2 }
        #expect(stoppedDriver.stopCount == 1)
        await stoppedOutput.stopSpeaker()
    }

    @Test
    func engineStoppedByConfigurationChangeEndsTheOutputAndTheNextPCMStartsAFreshOne() async throws {
        let driver = StubDriver()
        let output = makeOutput(driver: driver)
        let block = Data(repeating: 1, count: Self.blockByteCount)

        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.scheduledBlocks.count == 1 }

        // Notification delivered only after the engine stopped: this output ends, and blocks queued before the stop do not count as played.
        driver.setRunning(false)
        driver.emitConfigurationChange()
        try await waitUntil { driver.stopCount == 1 }
        driver.finishAll()
        #expect(output.statistics == UACSpeakerOutput.Statistics())

        await output.submitSpeakerPCM(block)
        try await waitUntil { driver.startCount == 2 }
        await output.stopSpeaker()
    }

    /// Volume takes effect at commit time: 0/0.5/1.0 each apply to every sample itself, and queued blocks are unaffected by later volume changes
    /// (plugin-link-v1 "Speaker channel › Host output").
    @Test
    func volumeGainScalesSubmitsAndAppliesOnlyToLaterSubmits() async throws {
        let halfDriver = StubDriver()
        let halfOutput = makeOutput(driver: halfDriver, volume: 0.5)
        // Repeat the same set of values within one whole block (640 samples): scaling looks only at each sample itself.
        let original: [Int16] = [16_384, -16_384, 0, 12_345]
        let samples = Array(repeating: original, count: 160).flatMap { $0 }

        await halfOutput.submitSpeakerPCM(Self.pcm(from: samples))
        try await waitUntil { halfDriver.scheduledBlocks.count == 1 }
        let halved: [Int16] = [8_192, -8_192, 0, 6_172]
        #expect(Self.samples(of: halfDriver.scheduledBlocks[0]) == Array(repeating: halved, count: 160).flatMap { $0 })
        await halfOutput.stopSpeaker()

        // Gain 1.0 goes through directly: bytes are bit-identical, extreme samples included.
        let fullSamples = (0..<640).map { $0 % 2 == 0 ? Int16.max : Int16.min }
        let fullDriver = StubDriver()
        let fullOutput = makeOutput(driver: fullDriver, volume: 1)
        await fullOutput.submitSpeakerPCM(Self.pcm(from: fullSamples))
        try await waitUntil { fullDriver.scheduledBlocks.count == 1 }
        #expect(fullDriver.scheduledBlocks[0] == Self.pcm(from: fullSamples))
        await fullOutput.stopSpeaker()

        // Gain 0 mutes the whole block.
        let zeroDriver = StubDriver()
        let zeroOutput = makeOutput(driver: zeroDriver, volume: 0)
        await zeroOutput.submitSpeakerPCM(Self.pcm(from: [Int16](repeating: -20_000, count: 640)))
        try await waitUntil { zeroDriver.scheduledBlocks.count == 1 }
        #expect(zeroDriver.scheduledBlocks[0] == Data(count: Self.blockByteCount))
        await zeroOutput.stopSpeaker()

        // Chunks already committed to the queue are unaffected; commits arriving later are scaled by the new volume.
        let changeDriver = StubDriver()
        let volume = VolumeProvider()
        let changeOutput = UACSpeakerOutput(
            driver: changeDriver,
            configuration: UACSpeakerOutput.Configuration(
                maximumQueuedBytes: 10 * 32_000 * 2, idleRelease: 60),
            volumeProvider: { volume.current })
        await changeOutput.submitSpeakerPCM(Self.pcm(from: [Int16](repeating: 10_000, count: 640)))
        try await waitUntil { changeDriver.scheduledBlocks.count == 1 }
        #expect(Self.samples(of: changeDriver.scheduledBlocks[0]) == [Int16](repeating: 10_000, count: 640))
        volume.set(0.25)
        await changeOutput.submitSpeakerPCM(Self.pcm(from: [Int16](repeating: 10_000, count: 640)))
        try await waitUntil { changeDriver.scheduledBlocks.count == 2 }
        #expect(Self.samples(of: changeDriver.scheduledBlocks[1]) == [Int16](repeating: 2_500, count: 640))
        await changeOutput.stopSpeaker()
    }
}
