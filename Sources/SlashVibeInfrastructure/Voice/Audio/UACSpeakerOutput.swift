import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public enum UACSpeakerOutputError: LocalizedError, Sendable, Equatable {
    case deviceUnavailable
    case recordPermissionRequired
    case outputUnavailable

    public var errorDescription: String? {
        switch self {
        case .deviceUnavailable:
            return "SlashVibe USB speaker is unavailable."
        case .recordPermissionRequired:
            return "SlashVibe USB speaker needs microphone permission: the speaker and the microphone are one audio device."
        case .outputUnavailable:
            return "SlashVibe USB speaker output could not be started."
        }
    }
}

/// CoreAudio output for the V6 speaker (the host exit of the plugin-link-v1 "speaker channel"): linear16,
/// 32 kHz, mono PCM is bound to the V6 output device for playback, with no host resampling. The output device is found by SlashVibe's
/// USB identity, and the system default output is not changed.
///
/// Lifecycle and buffering:
/// - Output starts only on the first PCM block; once the queue drains and no new PCM arrives within `idleRelease`, it stops and returns the speaker to
///   the device — firmware silences local prompt tones while UAC output is active.
/// - `stopSpeaker()` stops immediately and discards audio not yet played.
/// - The buffer is bounded: when scheduled-but-unplayed audio exceeds `maximumQueuedBytes`, newly arrived blocks are dropped and counted.
///
/// Gain (the volume conversion of plugin-link-v1 "speaker channel › host output"): read through `volumeProvider`
/// at each submission and applied only to the amplitude of this submission's PCM samples; 1.0 passes through.
///
/// The V6 microphone and speaker are the same CoreAudio device, and macOS manages it under microphone permission: before outputting to the SlashVibe
/// device the app must already have microphone authorization; when not authorized, the call that binds the device waits until the system prompt is answered.
/// Output-only devices (the speaker selected by the simulated device) are not subject to this constraint.
public final class UACSpeakerOutput: DevicePluginSpeakerSinkPort, @unchecked Sendable {
    /// Injectable surface of the output driver: the real implementation binds the device, starts the engine and schedules playback; tests record with a double.
    protocol Driver: Sendable {
        /// Start output. Throws when the device is not present or the engine cannot start.
        func start() throws
        /// Schedule one block of 32 kHz mono S16LE PCM; its byte count is called back once this block finishes playing.
        func schedule(_ block: Data, completion: @escaping @Sendable (Int) -> Void)
        /// Whether the output engine is currently running.
        var isOutputRunning: Bool { get }
        /// USB node associated with the engine’s current output device.
        var physicalUSBRegistryID: UInt64? { get }
        /// Stops output and discards queued blocks that have not played.
        func stop()
        /// Register a notification for engine configuration changes. The notification is delivered on the engine's internal queue, and the registered closure may only forward.
        func setEngineConfigurationChangeHandler(_ handler: @escaping @Sendable () -> Void)
    }

    public struct Configuration: Sendable, Equatable {
        /// 20 ms: the same granularity as the plugin's send convention; blocks are cut by it.
        public var blockByteCount = 20 * 32_000 / 1_000 * 2
        /// Upper bound of scheduled-but-unplayed audio, 10 seconds.
        public var maximumQueuedBytes = 10 * 32_000 * 2
        /// How long output is kept after the queue drains: within this time the next PCM block continues to use the same output.
        public var idleRelease: TimeInterval = 1

        public init(
            blockByteCount: Int = 20 * 32_000 / 1_000 * 2,
            maximumQueuedBytes: Int = 10 * 32_000 * 2,
            idleRelease: TimeInterval = 1
        ) {
            self.blockByteCount = blockByteCount
            self.maximumQueuedBytes = maximumQueuedBytes
            self.idleRelease = idleRelease
        }
    }

    /// Interval of the drop and start-failure evidence lines: the first leaves a trace, then one line every this many blocks.
    private static let logInterval = 50

    private let driver: any Driver
    private let configuration: Configuration
    /// Read gain on the output queue for every submission. The provider owns the value and handles synchronization.
    private let volumeProvider: @Sendable (UInt64?) -> Double
    /// The serial output queue keeps device binding off the caller’s thread while it waits for the audio service.
    private let queue = DispatchQueue(label: "com.slashvibe.speaker-output", qos: .userInitiated)
    private let lock = NSLock()
    // queue and the completion callback are accessed via lock.
    private var remainder: [UInt8] = []
    private var isRunning = false
    /// Incremented on each stop; the completion callback of blocks scheduled before the stop is invalidated by it.
    private var generation = 0
    private var queuedBytes = 0
    private var idleCheckArmed = false
    private var submittedBytes = 0
    private var playedBytes = 0
    private var droppedBlocks = 0
    private var failedStarts = 0

    /// Accumulations for this output: bytes submitted and played, blocks dropped when the buffer was full, number of start failures,
    /// bytes scheduled but not yet played. Cleared when output stops, and the accumulated values go into the stop log line.
    struct Statistics: Equatable {
        var submittedBytes = 0
        var playedBytes = 0
        var droppedBlocks = 0
        var failedStarts = 0
        var queuedBytes = 0
    }

    var statistics: Statistics {
        lock.withLock {
            Statistics(
                submittedBytes: submittedBytes,
                playedBytes: playedBytes,
                droppedBlocks: droppedBlocks,
                failedStarts: failedStarts,
                queuedBytes: queuedBytes)
        }
    }

    public convenience init(
        deviceProvider: @escaping @Sendable () -> SlashVibeUACAudioDeviceDescriptor? = {
            SlashVibeUACDeviceCatalog.slashVibeSpeakerDevice()
        },
        volumeProvider: @escaping @Sendable () -> Double = { 1.0 }
    ) {
        self.init(driver: UACSpeakerEngineDriver(deviceProvider: deviceProvider), volumeProvider: volumeProvider)
    }

    public convenience init(
        deviceProvider: @escaping @Sendable () -> SlashVibeUACAudioDeviceDescriptor?,
        deviceVolumeProvider: @escaping @Sendable (UInt64?) -> Double
    ) {
        self.init(driver: UACSpeakerEngineDriver(deviceProvider: deviceProvider), deviceVolumeProvider: deviceVolumeProvider)
    }

    convenience init(
        driver: any Driver,
        configuration: Configuration = Configuration(),
        volumeProvider: @escaping @Sendable () -> Double = { 1.0 }
    ) {
        self.init(driver: driver, configuration: configuration, deviceVolumeProvider: { _ in volumeProvider() })
    }

    init(
        driver: any Driver,
        configuration: Configuration = Configuration(),
        deviceVolumeProvider: @escaping @Sendable (UInt64?) -> Double
    ) {
        self.driver = driver
        self.configuration = configuration
        self.volumeProvider = deviceVolumeProvider
        installEngineConfigurationChangeHandler()
    }

    private func installEngineConfigurationChangeHandler() {
        driver.setEngineConfigurationChangeHandler { [weak self] in
            self?.queue.async { self?.handleEngineConfigurationChange() }
        }
    }

    public func submitSpeakerPCM(_ pcm: Data) async {
        guard !pcm.isEmpty else { return }
        queue.async { [weak self] in
            self?.submit(pcm)
        }
    }

    public func stopSpeaker() async {
        queue.async { [weak self] in
            self?.stopOutput(reason: "sessionEnd")
        }
    }

    // MARK: - Output queue (executed on the serial queue)

    private func submit(_ pcm: Data) {
        let running = lock.withLock { isRunning }
        guard running || startOutput() else { return }
        let scaled = Self.scaledByVolume(pcm, gain: volumeProvider(driver.physicalUSBRegistryID))
        let blocks = cutBlocks(lock.withLock {
            remainder + scaled
        })
        lock.withLock { remainder = blocks.remainder }
        for block in blocks.blocks {
            let fits = lock.withLock { () -> Bool in
                guard queuedBytes + block.count <= configuration.maximumQueuedBytes else { return false }
                queuedBytes += block.count
                return true
            }
            guard fits else {
                recordDrop()
                continue
            }
            let generation = lock.withLock { self.generation }
            driver.schedule(block) { [weak self] byteCount in
                self?.blockFinished(byteCount, generation: generation)
            }
        }
        lock.withLock { submittedBytes += blocks.byteCount }
    }

    private func startOutput() -> Bool {
        do {
            try driver.start()
        } catch {
            let shown: (count: Int, shown: Bool) = lock.withLock {
                failedStarts += 1
                return (failedStarts, failedStarts == 1 || failedStarts % Self.logInterval == 0)
            }
            if shown.shown {
                SlashVibeLog.log(
                    "plugin.speaker output unavailable attempts=\(shown.count) error=\(error)",
                    category: .devicePlugin, level: .error)
            }
            return false
        }
        lock.withLock { isRunning = true }
        SlashVibeLog.log("plugin.speaker output started", category: .devicePlugin, level: .notice)
        return true
    }

    /// The engine stopped by itself due to an audio hardware configuration change (AVAudioEngine.h "AVAudioEngineConfigurationChangeNotification"):
    /// end this output and discard queued audio; the next PCM block starts a new one. After a stopped engine is restarted in place, the player
    /// node no longer renders the blocks queued before the stop, so it is not restarted in place.
    private func handleEngineConfigurationChange() {
        guard lock.withLock({ isRunning }), !driver.isOutputRunning else { return }
        SlashVibeLog.log(
            "plugin.speaker output lost: engine stopped by a configuration change, queued audio dropped",
            category: .devicePlugin, level: .error)
        stopOutput(reason: "configurationChange")
    }

    private func blockFinished(_ byteCount: Int, generation: Int) {
        // Executed on the driver's completion callback, which may be the output queue's own thread: only take the lock here, do not synchronously hop back onto the queue.
        let armed = lock.withLock { () -> Bool in
            guard self.generation == generation, isRunning else { return false }
            queuedBytes -= byteCount
            playedBytes += byteCount
            guard queuedBytes == 0, !idleCheckArmed else { return false }
            idleCheckArmed = true
            return true
        }
        guard armed else { return }
        queue.asyncAfter(deadline: .now() + configuration.idleRelease) { [weak self] in
            self?.releaseIfIdle()
        }
    }

    private func releaseIfIdle() {
        let idle = lock.withLock { () -> Bool in
            idleCheckArmed = false
            return isRunning && queuedBytes == 0
        }
        guard idle else { return }
        stopOutput(reason: "idle")
    }

    private func stopOutput(reason: String) {
        let stopped = lock.withLock { () -> (submitted: Int, played: Int, dropped: Int)? in
            guard isRunning else { return nil }
            isRunning = false
            generation += 1
            remainder = []
            queuedBytes = 0
            idleCheckArmed = false
            let totals = (submittedBytes, playedBytes, droppedBlocks)
            submittedBytes = 0
            playedBytes = 0
            droppedBlocks = 0
            failedStarts = 0
            return totals
        }
        guard let stopped else { return }
        driver.stop()
        SlashVibeLog.log(
            "plugin.speaker output stopped reason=\(reason) submitted=\(stopped.submitted)B " +
            "played=\(stopped.played)B droppedBlocks=\(stopped.dropped)",
            category: .devicePlugin, level: .notice)
    }

    private func recordDrop() {
        let shown = lock.withLock { () -> Bool in
            droppedBlocks += 1
            return droppedBlocks == 1 || droppedBlocks % Self.logInterval == 0
        }
        guard shown else { return }
        SlashVibeLog.log(
            "plugin.speaker blocks dropped reason=bufferFull total=\(lock.withLock { droppedBlocks })",
            category: .devicePlugin, level: .warning)
    }

    /// Cut by `blockByteCount`; the remainder shorter than one block is left for the next submission.
    private func cutBlocks(_ samples: [UInt8]) -> (blocks: [Data], remainder: [UInt8], byteCount: Int) {
        let size = configuration.blockByteCount
        var blocks: [Data] = []
        var offset = 0
        while offset + size <= samples.count {
            blocks.append(Data(samples[offset..<offset + size]))
            offset += size
        }
        return (blocks, Array(samples[offset...]), samples.count)
    }

    /// Scale the amplitude of linear16 (little-endian) samples by gain; gain 1.0 passes through. A gain in 0…1 cannot overflow
    /// Int16, so clamping only guards against out-of-range configuration. Only complete samples are scaled; a trailing half sample is kept as is.
    private static func scaledByVolume(_ pcm: Data, gain: Double) -> [UInt8] {
        guard gain != 1 else { return Array(pcm) }
        var output = [UInt8](pcm)
        for index in 0..<(output.count / 2) {
            let sample = Int16(bitPattern: (UInt16(output[index * 2 + 1]) << 8) | UInt16(output[index * 2]))
            let scaled = Int16(clamping: Int(Double(sample) * gain))
            output[index * 2] = UInt8(truncatingIfNeeded: scaled)
            output[index * 2 + 1] = UInt8(truncatingIfNeeded: scaled >> 8)
        }
        return output
    }
}

extension UACSpeakerOutput.Driver {
    var physicalUSBRegistryID: UInt64? { nil }
}

/// The output unit binds to the SlashVibe device. The player supplies 32 kHz mono PCM,
/// and the engine’s mixer adapts it to the hardware output format.
///
/// The engine, player node and observer are read and written only on the output queue. The output unit is first built on the system default device and then rebound, and the rebinding makes the
/// engine receive a configuration-change notification. This notification must be registered before start: without registration the engine stops by itself after start about once every five starts;
/// after registration this drops to about one percent, and the rest is cleaned up by the output side.
final class UACSpeakerEngineDriver: UACSpeakerOutput.Driver, @unchecked Sendable {
    private let deviceProvider: @Sendable () -> SlashVibeUACAudioDeviceDescriptor?
    private let format = AVAudioFormat(standardFormatWithSampleRate: 32_000, channels: 1)!
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var configurationObserver: NSObjectProtocol?
    private var physicalUSBBinding: (audioDeviceID: AudioDeviceID, registryID: UInt64)?
    /// Set before the engine starts, then read on the engine’s internal queue.
    private nonisolated(unsafe) var configurationChangeHandler: (@Sendable () -> Void)?

    init(deviceProvider: @escaping @Sendable () -> SlashVibeUACAudioDeviceDescriptor?) {
        self.deviceProvider = deviceProvider
    }

    func setEngineConfigurationChangeHandler(_ handler: @escaping @Sendable () -> Void) {
        configurationChangeHandler = handler
    }

    func start() throws {
        guard let device = deviceProvider(),
              let deviceID = AudioInputDeviceCatalog.deviceID(forUID: device.uid) else {
            throw UACSpeakerOutputError.deviceUnavailable
        }
        guard !device.isSlashVibeUAC
                || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw UACSpeakerOutputError.recordPermissionRequired
        }
        // Build a new engine on every start: the UID changes after the device is re-enumerated, and the binding follows that run's device.
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        guard let outputUnit = engine.outputNode.audioUnit else {
            throw UACSpeakerOutputError.outputUnavailable
        }
        var boundDeviceID = deviceID
        let status = AudioUnitSetProperty(
            outputUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &boundDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw UACSpeakerOutputError.outputUnavailable
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        // Register the notification before starting: whether anyone is listening to it at start decides the probability that the engine stops by itself after start.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.configurationChangeHandler?()
        }
        do {
            try engine.start()
        } catch {
            NotificationCenter.default.removeObserver(observer)
            throw error
        }
        player.play()
        self.configurationObserver = observer
        self.engine = engine
        self.player = player
        self.physicalUSBBinding = device.physicalUSBRegistryID.map { (deviceID, $0) }
    }

    func schedule(_ block: Data, completion: @escaping @Sendable (Int) -> Void) {
        guard let player, let buffer = floatBuffer(from: block) else {
            completion(block.count)
            return
        }
        player.scheduleBuffer(buffer) { completion(block.count) }
        // The player node stops once it drains the queue; schedule playback once more so newly arrived blocks keep sounding.
        player.play()
    }

    var isOutputRunning: Bool {
        engine?.isRunning ?? false
    }

    var physicalUSBRegistryID: UInt64? {
        guard let binding = physicalUSBBinding, let outputUnit = engine?.outputNode.audioUnit else { return nil }
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            outputUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &deviceID, &size)
        return status == noErr && deviceID == binding.audioDeviceID ? binding.registryID : nil
    }

    func stop() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        physicalUSBBinding = nil
    }

    /// linear16 to Float32; for an odd byte count the trailing half sample is dropped.
    private func floatBuffer(from block: Data) -> AVAudioPCMBuffer? {
        let frameCount = block.count / 2
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let samples = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        block.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let input = raw.bindMemory(to: Int16.self)
            for index in 0..<frameCount {
                samples[index] = Float(input[index]) / 3_2768
            }
        }
        return buffer
    }
}
