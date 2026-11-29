import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Concrete adapter used for child-process assembly: connects the IPC server's projection port to `CDCTransport`.
public struct CDCProjectionTransport: DisplayProjectionTransport, @unchecked Sendable {
    private let transport: CDCTransport

    public init(transport: CDCTransport) {
        self.transport = transport
    }

    public var hasCurrentProjectionBinding: Bool {
        transport.hasCurrentProjectionBinding
    }

    public var snapshotResults: AsyncStream<DisplaySnapshotResult> {
        transport.snapshotResults
    }

    public func currentProjectionContext(
        expectedGeneration: EndpointBindingGeneration
    ) -> CDCProjectionContext? {
        transport.currentProjectionContext(expectedGeneration: expectedGeneration)
            .map { CDCProjectionContext(binding: $0.binding, deviceInfo: $0.deviceInfo) }
    }

    public func publishProjection(
        _ frames: [ScreenPacketFrame],
        context: CDCProjectionContext
    ) async -> DisplayProjectionReceipt {
        await transport.publishProjection(
            frames,
            context: .init(binding: context.binding, deviceInfo: context.deviceInfo)
        )
    }
}
