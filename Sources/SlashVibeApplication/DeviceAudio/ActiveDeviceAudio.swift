import Foundation
import SlashVibeDomain

/// Audio of the current device endpoint: the microphone and speaker follow the endpoint (ADR 0008 decision 11). Who owns the endpoint is arbitrated by the device availability
/// observer, and this only forwards by the ruling: capture goes to the current endpoint's microphone, and the plugin's speaker PCM goes to the current endpoint's
/// speaker. There is no fallback — if the endpoint's microphone cannot start and another microphone is swapped in, what the user says to the device would not be received.
/// When no endpoint is in charge, or the current endpoint has no microphone or speaker configured, capture reports unavailable and PCM is discarded.
public final class ActiveDeviceAudio: HardwareRoutableAudioInputSource, DevicePluginSpeakerSinkPort,
    @unchecked Sendable
{
    public typealias Endpoint = DeviceServiceAvailabilityObserver.Endpoint

    public enum CaptureError: Error {
        /// No endpoint is in charge, or the current endpoint has no microphone configured.
        case microphoneUnavailable
    }

    /// Merged microphone levels of both ends.
    public let audioLevels: AsyncStream<AudioLevelSample>

    private let permissionSource: any AudioInputSource
    private let route: AudioRoute
    private let levelForwardingTasks: [Task<Void, Never>]

    /// - Parameters:
    ///   - physicalSpeaker: the real device's speaker; nil when the host has no usable speaker output.
    ///   - simulatedMicrophone: the simulated device's microphone (the input device selected by the user); nil when not configured.
    ///   - simulatedSpeaker: the simulated device's speaker (the output device selected by the user); nil when not configured.
    public init(
        physicalMicrophone: any AudioInputSource,
        physicalSpeaker: (any DevicePluginSpeakerSinkPort)?,
        simulatedMicrophone: (any AudioInputSource)? = nil,
        simulatedSpeaker: (any DevicePluginSpeakerSinkPort)? = nil
    ) {
        permissionSource = physicalMicrophone
        route = AudioRoute(
            physicalMicrophone: physicalMicrophone,
            physicalSpeaker: physicalSpeaker,
            simulatedMicrophone: simulatedMicrophone,
            simulatedSpeaker: simulatedSpeaker)

        var capturedContinuation: AsyncStream<AudioLevelSample>.Continuation?
        audioLevels = AsyncStream { capturedContinuation = $0 }
        let levels = capturedContinuation!
        levelForwardingTasks = [physicalMicrophone, simulatedMicrophone].compactMap { $0 }.map { microphone in
            Task {
                for await level in microphone.audioLevels {
                    levels.yield(level)
                }
            }
        }
    }

    deinit {
        levelForwardingTasks.forEach { $0.cancel() }
    }

    /// Connect to the endpoint stream of the device availability observer; afterwards the microphone and speaker follow the endpoint.
    public func follow(_ endpoints: AsyncStream<Endpoint?>) {
        let route = route
        Task {
            for await endpoint in endpoints {
                await route.endpointChanged(endpoint)
            }
        }
    }

    /// Whether the current endpoint has a microphone configured.
    public func hasMicrophone() async -> Bool {
        await route.microphone() != nil
    }

    /// Microphone authorization is app-level and independent of the endpoint's device; it can be answered even when there is no endpoint.
    public func currentRecordPermissionStatus() -> AudioInputPermissionStatus {
        permissionSource.currentRecordPermissionStatus()
    }

    public func requestRecordPermission() async -> AudioInputPermissionStatus {
        await permissionSource.requestRecordPermission()
    }

    /// The endpoint's microphone is the device microphone, with no other route to choose.
    public func prepareForHardwareSource(_ source: HardwareSourceKind) async {}

    public func isCapturingFromDeviceMicrophone() async -> Bool {
        await route.isCapturing()
    }

    public func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        guard let microphone = await route.microphone() else { throw CaptureError.microphoneUnavailable }
        // The endpoint changed while the previous capture has not stopped: stop it first, so the two ends do not hold the microphone at the same time.
        if let previous = await route.takeCapture() {
            await previous.stopCapture()
        }
        let stream = try await microphone.startCapture()
        await route.recordCapture(microphone)
        return stream
    }

    public func stopCapture() async {
        if let microphone = await route.takeCapture() {
            await microphone.stopCapture()
        }
    }

    public func submitSpeakerPCM(_ pcm: Data) async {
        guard let speaker = await route.speaker() else { return }
        await speaker.submitSpeakerPCM(pcm)
    }

    /// Stop the speakers of both ends: leave no residual sound on the old endpoint when the endpoint switches.
    public func stopSpeaker() async {
        for speaker in await route.speakers() {
            await speaker.stopSpeaker()
        }
    }
}

/// Endpoint arbitration and bookkeeping of in-flight capture.
private actor AudioRoute {
    private let physicalMicrophone: any AudioInputSource
    private let physicalSpeaker: (any DevicePluginSpeakerSinkPort)?
    private let simulatedMicrophone: (any AudioInputSource)?
    private let simulatedSpeaker: (any DevicePluginSpeakerSinkPort)?
    private var active: ActiveDeviceAudio.Endpoint?
    private var capturing: (any AudioInputSource)?

    init(
        physicalMicrophone: any AudioInputSource,
        physicalSpeaker: (any DevicePluginSpeakerSinkPort)?,
        simulatedMicrophone: (any AudioInputSource)?,
        simulatedSpeaker: (any DevicePluginSpeakerSinkPort)?
    ) {
        self.physicalMicrophone = physicalMicrophone
        self.physicalSpeaker = physicalSpeaker
        self.simulatedMicrophone = simulatedMicrophone
        self.simulatedSpeaker = simulatedSpeaker
    }

    func endpointChanged(_ endpoint: ActiveDeviceAudio.Endpoint?) {
        active = endpoint
    }

    func microphone() -> (any AudioInputSource)? {
        switch active {
        case .physicalDevice: physicalMicrophone
        case .simulator: simulatedMicrophone
        case nil: nil
        }
    }

    func speaker() -> (any DevicePluginSpeakerSinkPort)? {
        switch active {
        case .physicalDevice: physicalSpeaker
        case .simulator: simulatedSpeaker
        case nil: nil
        }
    }

    func speakers() -> [any DevicePluginSpeakerSinkPort] {
        [physicalSpeaker, simulatedSpeaker].compactMap { $0 }
    }

    func recordCapture(_ microphone: any AudioInputSource) {
        capturing = microphone
    }

    func isCapturing() -> Bool {
        capturing != nil
    }

    func takeCapture() -> (any AudioInputSource)? {
        defer { capturing = nil }
        return capturing
    }
}
