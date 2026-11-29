import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceRuntimeCore

/// Hands out the serial port double connection factories in order.
final class CDCConnectionFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [any CDCConnection]

    init(_ connections: [any CDCConnection]) {
        self.connections = connections
    }

    func next() -> any CDCConnection {
        lock.withLock {
            precondition(!connections.isEmpty, "the test ran out of serial connections")
            return connections.removeFirst()
        }
    }
}

/// Records every connection state published by the transport layer.
final class CDCStateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ScreenConnectionState] = []

    init(stream: AsyncStream<ScreenConnectionState>) {
        Task {
            for await state in stream {
                lock.withLock { stored.append(state) }
            }
        }
    }

    var values: [ScreenConnectionState] { lock.withLock { stored } }

    func contains(phase: ScreenConnectionPhase, generation: UInt64? = nil) -> Bool {
        values.contains { $0.phase == phase && (generation == nil || $0.bindingGeneration?.rawValue == generation) }
    }

    func latest(where predicate: (ScreenConnectionState) -> Bool) -> ScreenConnectionState? {
        values.last(where: predicate)
    }
}

/// Records every observation on the inbound event stream.
final class CDCEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ScreenInboundObservation] = []

    init(stream: AsyncStream<ScreenInboundObservation>) {
        Task {
            for await observation in stream {
                lock.withLock { stored.append(observation) }
            }
        }
    }

    var observations: [ScreenInboundObservation] { lock.withLock { stored } }
    var events: [ScreenInboundEvent] { observations.map(\.event) }

    var sourceSwitchSamples: [UInt32] {
        events.compactMap {
            guard case .sourceSwitchRequested(let sampledMilliseconds) = $0 else { return nil }
            return sampledMilliseconds
        }
    }
}

/// Records every result the device gives for an already sent snapshot.
final class CDCResultRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DisplaySnapshotResult] = []

    init(stream: AsyncStream<DisplaySnapshotResult>) {
        Task {
            for await result in stream {
                lock.withLock { stored.append(result) }
            }
        }
    }

    var values: [DisplaySnapshotResult] { lock.withLock { stored } }
}

/// Records every reply on the settings response stream.
final class CDCSettingsRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ScreenSettingsResponse] = []

    init(stream: AsyncStream<ScreenSettingsResponse>) {
        Task {
            for await response in stream {
                lock.withLock { stored.append(response) }
            }
        }
    }

    var values: [ScreenSettingsResponse] { lock.withLock { stored } }
}

/// Records every value taken from the display channel stream.
final class CDCChannelRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DisplayChannel] = []

    init(stream: AsyncStream<DisplayChannel>) {
        Task {
            for await channel in stream {
                lock.withLock { stored.append(channel) }
            }
        }
    }

    var values: [DisplayChannel] { lock.withLock { stored } }
}

/// Records every event on the plugin input stream.
final class CDCPluginInputRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DevicePluginDisplayInputEvent] = []

    init(stream: AsyncStream<DevicePluginDisplayInputEvent>) {
        Task {
            for await event in stream {
                lock.withLock { stored.append(event) }
            }
        }
    }

    var values: [DevicePluginDisplayInputEvent] { lock.withLock { stored } }
}

/// Double of the vendor bulk exit of the plugin display session: records writes.
final class CDCBulkConnection: PluginDisplayBulkConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Data] = []
    private var closed = false

    func open() async throws {}

    func write(_ data: Data) async throws {
        lock.withLock { stored.append(data) }
    }

    func close() async {
        lock.withLock { closed = true }
    }

    var writes: [Data] { lock.withLock { stored } }
    var isClosed: Bool { lock.withLock { closed } }
}

/// Records every commit notification given by the publisher.
final class CDCCommitRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DisplayProjectionCommit] = []

    init(stream: AsyncStream<DisplayProjectionCommit>) {
        Task {
            for await commit in stream {
                lock.withLock { stored.append(commit) }
            }
        }
    }

    var values: [DisplayProjectionCommit] { lock.withLock { stored } }

    /// Sequence numbers of committed snapshots, in acknowledgement order.
    var appliedSequences: [UInt64] {
        values.compactMap { if case .applied(let sequence, _) = $0 { sequence } else { nil } }
    }
}

/// Polls until the condition holds; on timeout records one failure and throws.
func screenLinkEventually(
    timeout: Duration = .seconds(3),
    _ condition: @Sendable () async -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("the condition was not met before the timeout")
    throw CDCConnectionDoubleError.conditionNotMet
}

enum CDCHex {
    static func data(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map {
            UInt8(text.dropFirst($0).prefix(2), radix: 16)!
        })
    }
}
