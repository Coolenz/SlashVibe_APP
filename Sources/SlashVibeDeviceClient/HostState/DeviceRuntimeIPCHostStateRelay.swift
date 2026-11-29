import Foundation
import OSLog
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
public final class DeviceRuntimeIPCHostStateRelay {
    private struct Delivery: Equatable {
        let state: HostDisplayPowerState
        let generation: EndpointBindingGeneration
    }

    private static let logger = Logger(subsystem: "com.slashvibe.desktop", category: "displayPower")
    private let connectionStates: AsyncStream<ScreenConnectionState>
    private let send: @MainActor (HostDisplayPowerState, EndpointBindingGeneration) async throws -> Void
    private let sleepClock: any SleepClock
    private let retryDelays: [Duration]
    private var latestState: HostDisplayPowerState?
    private var generation: EndpointBindingGeneration?
    private var confirmed: Delivery?
    private var blocked: Delivery?
    private var retryCount = 0
    private var retryEpoch: UInt64 = 0
    private var connectionTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var stopped = false

    public convenience init(
        connectionStates: AsyncStream<ScreenConnectionState>,
        send: @escaping @MainActor (HostDisplayPowerState, EndpointBindingGeneration) async throws -> Void
    ) {
        self.init(connectionStates: connectionStates, sleepClock: ContinuousSleepClock(),
                  retryDelays: [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2)], send: send)
    }

    init(
        connectionStates: AsyncStream<ScreenConnectionState>,
        sleepClock: any SleepClock,
        retryDelays: [Duration],
        send: @escaping @MainActor (HostDisplayPowerState, EndpointBindingGeneration) async throws -> Void
    ) {
        self.connectionStates = connectionStates
        self.sleepClock = sleepClock
        self.retryDelays = retryDelays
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

    public func update(_ state: HostDisplayPowerState) {
        guard !stopped else { return }
        if latestState != state || blocked != nil { resetRetryWindow() }
        latestState = state
        scheduleSend()
    }

    public func stop() {
        stopped = true
        connectionTask?.cancel()
        sendTask?.cancel()
        resetRetryWindow()
        connectionTask = nil
    }

    deinit {
        connectionTask?.cancel()
        sendTask?.cancel()
        retryTask?.cancel()
    }

    private var desired: Delivery? {
        guard let latestState, let generation else { return nil }
        return Delivery(state: latestState, generation: generation)
    }

    private func receiveConnection(_ state: ScreenConnectionState) {
        let next = state.phase == .ready ? state.bindingGeneration : nil
        if next != generation {
            generation = next
            confirmed = nil
            resetRetryWindow()
        } else if state.phase == .ready {
            resetRetryWindow()
        }
        scheduleSend()
    }

    private func resetRetryWindow() {
        retryEpoch &+= 1
        retryTask?.cancel()
        retryTask = nil
        retryCount = 0
        blocked = nil
    }

    private func scheduleSend() {
        guard !stopped, sendTask == nil, retryTask == nil, let delivery = desired,
              delivery != confirmed, delivery != blocked else { return }
        // Starting a send invalidates the previous acknowledgment: when this send fails the result is unknown, and the device may have already applied the new state,
        // so afterwards the previous acknowledgment cannot be used to skip the reverse state.
        confirmed = nil
        sendTask = Task { [weak self, send] in
            do {
                try Task.checkCancellation()
                try await send(delivery.state, delivery.generation)
                Self.logger.notice("Host display state sent state=\(delivery.state.rawValue, privacy: .public) generation=\(delivery.generation.rawValue)")
                self?.complete(delivery, error: nil)
            } catch {
                self?.complete(delivery, error: error)
            }
        }
    }

    private func complete(_ delivery: Delivery, error: (any Error)?) {
        sendTask = nil
        guard !stopped else { return }
        if error == nil {
            if delivery.generation == generation { confirmed = delivery }
            if delivery == desired { resetRetryWindow() }
        } else if delivery == desired, let error {
            Self.logger.error("Host display state delivery failed state=\(delivery.state.rawValue, privacy: .public) generation=\(delivery.generation.rawValue) error=\(String(describing: error), privacy: .public)")
            if Self.isRetryable(error), retryCount < retryDelays.count {
                scheduleRetry(delivery)
            } else {
                blocked = delivery
                Self.logger.error("Host display state remains unsynchronized state=\(delivery.state.rawValue, privacy: .public) generation=\(delivery.generation.rawValue)")
            }
        }
        scheduleSend()
    }

    private func scheduleRetry(_ delivery: Delivery) {
        let delay = retryDelays[retryCount]
        retryCount += 1
        let epoch = retryEpoch
        retryTask = Task { [weak self, sleepClock] in
            do {
                try await sleepClock.sleep(for: delay)
                try Task.checkCancellation()
            } catch { return }
            guard let self, !stopped, retryEpoch == epoch, desired == delivery else { return }
            retryTask = nil
            scheduleSend()
        }
    }

    /// The device-side `CDCTransportError` arrives across the wire with its case name as domainTag (see
    /// "Domain error forwarding" in `DeviceRuntimeIPCGlue`); here it is classified by tag, without depending on
    /// the device module's error type. Retryable is the case where the runtime temporarily cannot write.
    private static func isRetryable(_ error: any Error) -> Bool {
        guard let error = error as? DeviceRuntimeIPCConnectionError else { return false }
        switch error {
        case .connectFailed:
            return false
        case .connClosed, .timeout, .capacityExceeded:
            return true
        case .ipc(_, let tag, _):
            return ["notConnected", "maintenanceSessionBusy", "maintenanceSessionReleased",
                    "runtimeSuspended", "staleWrite"].contains(tag)
        }
    }
}
