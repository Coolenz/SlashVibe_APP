import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Application-side façade of the CDC runtime. This adapter holds no additional serial resources.
public struct CDCRuntimeTransport: ScreenRuntimeTransport, @unchecked Sendable {
    private let transport: CDCTransport

    public init(transport: CDCTransport) { self.transport = transport }

    public var inboundEvents: AsyncStream<ScreenInboundObservation> { transport.inboundEvents }
    public var connectionStates: AsyncStream<ScreenConnectionState> { transport.connectionStates }
    public var supportsFragmentation: Bool { transport.supportsFragmentation }
    public var supportsBidirectionalEvents: Bool { transport.supportsBidirectionalEvents }

    public func start() async { await transport.start() }
    public func stop() async { await transport.stop() }
    public func sendInputCommand(_ input: ScreenInputEventKind) async throws {
        try await transport.sendInputCommand(input)
    }
    public func sendUserActionResult(
        _ result: USBUserActionResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        try await transport.sendUserActionResult(result, expectedGeneration: expectedGeneration)
    }
    public func sendOtherDictationResult(
        _ result: USBOtherDictationResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        try await transport.sendOtherDictationResult(result, expectedGeneration: expectedGeneration)
    }
}
