import Foundation

/// Accumulates the arrivals of an `AsyncStream` for polling assertions, and keeps the subscription alive. `isEnded` says
/// whether the stream has ended: a stream may still deliver what was published before it ended.
final class Arrivals<Element: Sendable>: @unchecked Sendable {
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Element] = []
        private var ended = false

        func append(_ element: Element) { lock.withLock { stored.append(element) } }
        func end() { lock.withLock { ended = true } }
        var values: [Element] { lock.withLock { stored } }
        var isEnded: Bool { lock.withLock { ended } }
    }

    private let buffer: Buffer
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<Element>) {
        let buffer = Buffer()
        self.buffer = buffer
        task = Task {
            for await element in stream {
                buffer.append(element)
            }
            buffer.end()
        }
    }

    deinit { task.cancel() }

    var values: [Element] { buffer.values }

    /// Whether the stream has ended; nothing more arrives after it.
    var isEnded: Bool { buffer.isEnded }
}
