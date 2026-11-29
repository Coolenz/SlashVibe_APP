import Foundation
import OSLog
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Notifies the device, via the `0x2A` on address 1, of the start and stop of dictation capture, and the device plays a prompt tone accordingly.
/// The turn counter keeps increasing within the process: the device only accepts a start larger than the previous turn, and it clears its turn state on generation change,
/// so continuing to increase after a generation change is enough; turns not ended before the generation change get no stop re-sent — a late stop would be discarded as out of order.
@MainActor
public final class DeviceRuntimeIPCRecordingStateRelay: DictationRecordingCuePort {
    private struct Round {
        let number: UInt32
        let generation: EndpointBindingGeneration
    }

    private struct Delivery {
        let state: USBRecordingState
        let generation: EndpointBindingGeneration
    }

    private static let logger = Logger(subsystem: "com.slashvibe.desktop", category: "recordingState")
    private let connectionStates: AsyncStream<ScreenConnectionState>
    private let send: @MainActor (USBRecordingState, EndpointBindingGeneration) async throws -> Void
    private var connectionTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    /// Pending notifications are sent serially in enqueue order: a start must arrive before the stop of the same turn.
    private var pending: [Delivery] = []
    private var stopped = false
    /// The connection generation when the device is ready; nil when no device is ready.
    private var readyGeneration: EndpointBindingGeneration?
    /// The most recently allocated turn.
    private var lastRound: UInt32 = 0
    /// Turns for which a start has been reported and a stop has not yet been reported.
    private var openRound: Round?

    public init(
        connectionStates: AsyncStream<ScreenConnectionState>,
        send: @escaping @MainActor (USBRecordingState, EndpointBindingGeneration) async throws -> Void
    ) {
        self.connectionStates = connectionStates
        self.send = send
    }

    public func start() {
        guard connectionTask == nil, !stopped else { return }
        let states = connectionStates
        connectionTask = Task { [weak self] in
            for await state in states {
                guard !Task.isCancelled else { break }
                self?.receiveConnection(state)
            }
        }
    }

    public func stop() {
        stopped = true
        connectionTask?.cancel()
        sendTask?.cancel()
        connectionTask = nil
        sendTask = nil
        pending.removeAll()
    }

    deinit {
        connectionTask?.cancel()
        sendTask?.cancel()
    }

    public func recordingStarted() {
        guard !stopped, let generation = readyGeneration else { return }
        lastRound &+= 1
        openRound = Round(number: lastRound, generation: generation)
        enqueue(USBRecordingState(phase: .started, round: lastRound), generation)
    }

    public func recordingStopped() {
        guard !stopped, let round = openRound else { return }
        openRound = nil
        enqueue(USBRecordingState(phase: .stopped, round: round.number), round.generation)
    }

    private func receiveConnection(_ state: ScreenConnectionState) {
        let next = state.phase == .ready ? state.bindingGeneration : nil
        guard next != readyGeneration else { return }
        readyGeneration = next
        openRound = nil
    }

    private func enqueue(_ state: USBRecordingState, _ generation: EndpointBindingGeneration) {
        pending.append(Delivery(state: state, generation: generation))
        scheduleSend()
    }

    private func scheduleSend() {
        guard !stopped, sendTask == nil, !pending.isEmpty else { return }
        let delivery = pending.removeFirst()
        sendTask = Task { [weak self, send] in
            do {
                try Task.checkCancellation()
                try await send(delivery.state, delivery.generation)
            } catch is CancellationError {
            } catch {
                Self.logger.notice(
                    "Recording state send failed phase=\(UInt(delivery.state.phase.rawValue), privacy: .public) round=\(UInt(delivery.state.round), privacy: .public) error=\(String(describing: error), privacy: .public)")
            }
            self?.sendDidFinish()
        }
    }

    private func sendDidFinish() {
        sendTask = nil
        scheduleSend()
    }
}
