import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public final class MergedPhysicalControlEventSource: PhysicalControlEventSource, @unchecked Sendable {
    public let events: AsyncStream<PhysicalControlEvent>

    private let continuation: AsyncStream<PhysicalControlEvent>.Continuation
    private var relayTasks: [Task<Void, Never>] = []

    public init(sources: [any PhysicalControlEventSource]) {
        var capturedContinuation: AsyncStream<PhysicalControlEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation!

        for source in sources {
            let task = Task { [continuation] in
                for await event in source.events {
                    continuation.yield(event)
                }
            }
            relayTasks.append(task)
        }
    }

    deinit {
        relayTasks.forEach { $0.cancel() }
        continuation.finish()
    }
}
