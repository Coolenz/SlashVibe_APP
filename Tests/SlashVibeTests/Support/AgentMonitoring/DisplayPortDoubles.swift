import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeApplication

/// The real device's ports with no device connected: nothing is ever reported and what is sent to it is dropped, as with no
/// SlashVibe plugged in. The streams stay open, like the runtime's. One object plays the three roles, as `DeviceRuntimeIPCClient` does.
final class UnconnectedRuntimePort: ScreenRuntimeTransport, ScreenInputDiagnosticsPort, DevicePluginInputSource,
    @unchecked Sendable {
    private let inbound = AsyncStream<ScreenInboundObservation>.makeStream()
    private let connections = AsyncStream<ScreenConnectionState>.makeStream()
    private let diagnostics = AsyncStream<ScreenDebugInputDiagnosticsObservation>.makeStream()
    private let pluginInput = AsyncStream<DevicePluginDisplayInputEvent>.makeStream()

    var inboundEvents: AsyncStream<ScreenInboundObservation> { inbound.stream }
    var connectionStates: AsyncStream<ScreenConnectionState> { connections.stream }
    var inputDiagnostics: AsyncStream<ScreenDebugInputDiagnosticsObservation> { diagnostics.stream }
    var pluginInputEvents: AsyncStream<DevicePluginDisplayInputEvent> { pluginInput.stream }
    let supportsFragmentation = true
    let supportsBidirectionalEvents = true

    func start() async {}
    func stop() async {}
    func sendInputCommand(_ input: ScreenInputEventKind) async throws {}
    func sendUserActionResult(
        _ result: USBUserActionResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {}
    func sendOtherDictationResult(
        _ result: USBOtherDictationResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {}
    func requestInputDiagnostics() async throws {}
}

/// The real device's snapshot link with no device connected: there is no binding to publish to.
final class UnconnectedProjectionLink: DisplayProjectionTransport, @unchecked Sendable {
    var hasCurrentProjectionBinding: Bool { false }

    func currentProjectionContext(
        expectedGeneration: EndpointBindingGeneration
    ) -> CDCProjectionContext? { nil }

    func publishProjection(
        _ frames: [ScreenPacketFrame], context: CDCProjectionContext
    ) async -> DisplayProjectionReceipt { .unavailable }

    var snapshotResults: AsyncStream<DisplaySnapshotResult> { AsyncStream { $0.finish() } }
}

/// The display's voice source with no voice session: always idle, no audio level.
@MainActor
final class IdleVoiceState: DisplayVoiceStateSource {
    private let activity = CurrentValueSubject<DisplayVoiceActivity, Never>(.idle)

    var voiceActivity: DisplayVoiceActivity { .idle }
    var audioLevelWindow: [AudioLevelSample] { [] }
    var voiceActivityPublisher: AnyPublisher<DisplayVoiceActivity, Never> { activity.eraseToAnyPublisher() }
}
