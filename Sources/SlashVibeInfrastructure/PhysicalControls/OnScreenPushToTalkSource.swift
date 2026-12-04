import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public final class OnScreenPushToTalkSource: PhysicalControlEventSource, @unchecked Sendable {
    public let events: AsyncStream<PhysicalControlEvent>
    private let continuation: AsyncStream<PhysicalControlEvent>.Continuation

    public init() {
        var capturedContinuation: AsyncStream<PhysicalControlEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation!
    }

    @MainActor
    public func sendPressed() {
        continuation.yield(
            PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkPressed)
        )
    }

    @MainActor
    public func sendReleased() {
        continuation.yield(
            PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkReleased)
        )
    }
}
