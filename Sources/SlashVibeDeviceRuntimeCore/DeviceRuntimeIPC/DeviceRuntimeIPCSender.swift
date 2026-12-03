import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Single-connection sender side. Control responses are not dropped (their count is bounded by the upper limit of accepted requests); events are
/// dropped by stream policy and the dropped count is back-filled.
/// Blocking writes occur only in the dedicated writer task; the enqueue path blocks no port read loop
/// (contract: the server's sends on any channel do not block the CDC read loop).
/// A write failure ends the connection.
public actor DeviceRuntimeIPCSender {
    /// Slow-write threshold: a normal write takes sub-millisecond; exceeding this means the peer's read side or the kernel buffer is applying pressure.
    private static let slowWriteMilliseconds: UInt64 = 100

    public struct Limits: Sendable, Equatable {
        public var eventFramesPerStream: Int = 64

        public init(eventFramesPerStream: Int = 64) {
            self.eventFramesPerStream = eventFramesPerStream
        }

        public static let `default` = Limits()
    }

    private struct BatchItem {
        let channel: DeviceRuntimeIPCChannel
        let kind: DeviceRuntimeIPCKind
        let payload: Data
    }

    private let limits: Limits
    private let fd: Int32
    private let log: @Sendable (String, LogLevel) -> Void
    private let onClosed: @Sendable () async -> Void

    private var controlQueue: [Data] = []
    private var eventQueues: [DeviceRuntimeIPCStream: [Data]] = [:]
    private var pendingDropped: [DeviceRuntimeIPCStream: UInt64] = [:]
    private var closed = false
    private var signal: AsyncStream<Void>.Continuation?
    private var writerTask: Task<Void, Never>?

    init(
        fd: Int32,
        limits: Limits = .default,
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in },
        onClosed: @escaping @Sendable () async -> Void
    ) {
        self.limits = limits
        self.fd = fd
        self.log = log
        self.onClosed = onClosed
    }

    /// Already ended due to a write failure or an explicit close.
    var isClosed: Bool { closed }

    func start() {
        guard writerTask == nil else { return }
        let (signals, continuation) = AsyncStream<Void>.makeStream()
        signal = continuation
        let sender = self
        let fd = fd
        let log = log
        writerTask = Task.detached(priority: .userInitiated) {
            for await _ in signals {
                while true {
                    let batch = await sender.takeBatch()
                    if batch.isEmpty { break }
                    var failed = false
                    for item in batch {
                        let frame = DeviceRuntimeIPCFrame(
                            channel: item.channel, kind: item.kind, payload: item.payload
                        )
                        let encoded = frame.encoded
                        let started = DispatchTime.now().uptimeNanoseconds
                        let failure = Self.writeAll(fd, encoded)
                        let elapsedMilliseconds =
                            (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                        if let failure {
                            log(
                                "ipc.write failed side=helper channel=\(item.channel.rawValue) kind=\(item.kind.rawValue) bytes=\(encoded.count) errno=\(failure) elapsed_ms=\(elapsedMilliseconds)",
                                .error)
                            // The trace of session termination must be left before closing the fd: once the fd closes the read loop is woken,
                            // and the conclusion there is only a result.
                            log("ipc.session end side=helper cause=senderClosed", .error)
                            failed = true
                            break
                        }
                        if elapsedMilliseconds >= Self.slowWriteMilliseconds {
                            log(
                                "ipc.write slow side=helper channel=\(item.channel.rawValue) kind=\(item.kind.rawValue) bytes=\(encoded.count) elapsed_ms=\(elapsedMilliseconds)",
                                .notice)
                        }
                    }
                    if failed {
                        await sender.finishClosed()
                        return
                    }
                }
            }
        }
    }

    func enqueueControl(_ response: DeviceRuntimeIPCResponse) {
        enqueueControlFrame(DeviceRuntimeIPCJSON.encode(response))
    }

    /// Generic frame enqueue for the control channel: responses and reverse requests (envelopes are isomorphic; the direction is distinguished by the send/receive side).
    func enqueueControlRequest(_ request: DeviceRuntimeIPCRequest) {
        enqueueControlFrame(DeviceRuntimeIPCJSON.encode(request))
    }

    private func enqueueControlFrame(_ payload: Data) {
        guard !closed else { return }
        controlQueue.append(payload)
        signal?.yield()
    }

    func enqueueEvent(_ stream: DeviceRuntimeIPCStream, payload: Data) {
        guard !closed else { return }
        if stream == .connectionStates || stream == .capabilities || stream == .displayChannelStates {
            // latest-wins: a replaced old value is a stale snapshot, not a receive gap, and is not counted.
            eventQueues[stream] = [payload]
        } else {
            var queue = eventQueues[stream] ?? []
            queue.append(payload)
            while queue.count > limits.eventFramesPerStream {
                queue.removeFirst()
                pendingDropped[stream, default: 0] += 1
            }
            eventQueues[stream] = queue
        }
        signal?.yield()
    }

    func close() async {
        await finishClosed()
    }

    private func finishClosed() {
        guard !closed else { return }
        closed = true
        signal?.finish()
        writerTask?.cancel()
        Darwin.close(fd)
        Task.detached { await self.onClosed() }
    }

    private func takeBatch() -> [BatchItem] {
        guard !closed else { return [] }
        var batch: [BatchItem] = []
        batch.append(contentsOf: controlQueue.map {
            BatchItem(channel: .control, kind: .message, payload: $0)
        })
        controlQueue.removeAll()

        for (stream, queue) in eventQueues {
            var first = true
            for payload in queue {
                let dropped = first ? pendingDropped.removeValue(forKey: stream) : nil
                first = false
                let envelope = DeviceRuntimeIPCEventEnvelope(
                    stream: stream.rawValue, payload: payload, dropped: dropped
                )
                batch.append(BatchItem(
                    channel: .events,
                    kind: .message,
                    payload: DeviceRuntimeIPCJSON.encode(envelope)
                ))
            }
        }
        eventQueues.removeAll()
        return batch
    }

    /// Blocking write of the full buffer; the connection has SO_SNDTIMEO and SO_NOSIGPIPE configured. Returning nil means the write finished,
    /// and non-nil is the errno on failure (an SO_SNDTIMEO timeout lands as EAGAIN).
    private nonisolated static func writeAll(_ fd: Int32, _ data: Data) -> Int32? {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < data.count {
                let written = write(fd, raw.baseAddress!.advanced(by: offset), data.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                if written < 0 && errno == EINTR {
                    continue
                }
                return errno
            }
            return nil
        }
    }
}
