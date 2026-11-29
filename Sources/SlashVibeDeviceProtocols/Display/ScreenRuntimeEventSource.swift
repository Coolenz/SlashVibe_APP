import Foundation

public protocol ScreenRuntimeEventSource: Sendable {
    var inboundEvents: AsyncStream<ScreenInboundObservation> { get }
    var connectionStates: AsyncStream<ScreenConnectionState> { get }
    var supportsFragmentation: Bool { get }
    var supportsBidirectionalEvents: Bool { get }

    func start() async
    func stop() async
}
