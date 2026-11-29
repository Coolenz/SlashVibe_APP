import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor DeviceInitializationCoordinator {
    private let screen: ScreenFirmwareUpdateCoordinator
    private let provider: any DeviceInitializationSessionStarter
    private let validateActivation: @Sendable () async throws -> Void
    private let isVoiceBusy: @Sendable () async -> Bool
    private let timeout: Duration
    private let pollInterval: Duration
    private var busy = false
    private var current = DeviceInitializationSnapshot()
    private var subscribers: [UUID: AsyncStream<DeviceInitializationSnapshot>.Continuation] = [:]

    public init(screen: ScreenFirmwareUpdateCoordinator, provider: any DeviceInitializationSessionStarter,
                validateActivation: @escaping @Sendable () async throws -> Void,
                isVoiceBusy: @escaping @Sendable () async -> Bool,
                timeout: Duration = .seconds(35), pollInterval: Duration = .milliseconds(500)) {
        self.screen = screen; self.provider = provider
        self.validateActivation = validateActivation; self.isVoiceBusy = isVoiceBusy
        self.timeout = timeout; self.pollInterval = pollInterval
    }

    public func snapshot() -> DeviceInitializationSnapshot { current }

    public func makeSnapshotStream() -> AsyncStream<DeviceInitializationSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }

    public func checkDevice() async throws { try await execute(checkOnly: true) }

    /// The caller owns this async operation, independently of a view's observation task.
    public func initialize(hallRange: DeviceHallRange = .default) async throws {
        try await execute(checkOnly: false, hallRange: hallRange)
    }

    private func execute(checkOnly: Bool, hallRange: DeviceHallRange = .default) async throws {
        guard !busy else { throw DeviceInitializationError.busy }
        busy = true
        defer { busy = false }
        var value = DeviceInitializationSnapshot()
        value.operationID = UUID()
        value.requestedHallRange = checkOnly ? nil : hallRange
        value.phase = checkOnly ? .checking : .preparing
        commit(value)
        do {
            try await screen.withPeripheralMaintenance { [self] in
                try await validateActivation()
                guard !(await isVoiceBusy()) else { throw DeviceInitializationError.busy }
                let session = try await provider.acquire()
                do {
                    try Task.checkCancellation()
                    guard !(await isVoiceBusy()) else { throw DeviceInitializationError.busy }
                    try await perform(checkOnly: checkOnly, hallRange: hallRange, session: session)
                    await session.release()
                } catch {
                    await session.release()
                    throw error
                }
            }
            value = current; value.phase = checkOnly ? .idle : .succeeded
            commit(value)
        } catch {
            let failure = Self.failure(error)
            value = current; value.failure = failure
            let attempted = value.phase == .running
            switch failure {
            case .timeout: value.phase = attempted ? .timedOut : .failed
            case .rejected, .deviceFailed, .busy, .notConnected, .unresolvedActivation,
                 .unsupportedDevice, .unsupportedFirmware, .invalidHallRange, .unsupportedHallRange:
                value.phase = .failed
            default: value.phase = attempted ? .outcomeUnknown : .failed
            }
            commit(value)
        }
    }

    private func perform(checkOnly: Bool, hallRange: DeviceHallRange, session: any DeviceInitializationSession) async throws {
        let capabilities = try await session.inspect()
        var value = current; value.capabilities = capabilities; commit(value)
        if checkOnly {
            if capabilities.supportsCombinedInitialization { try await session.preflight() }
            return
        }
        guard capabilities.supportsCombinedInitialization else {
            throw DeviceInitializationError.unsupportedFirmware(capabilities.txRevision)
        }
        guard hallRange == .default || capabilities.supportsCustomHallRange else {
            throw DeviceInitializationError.unsupportedHallRange
        }
        try await session.preflight()
        try Task.checkCancellation()
        guard !(await isVoiceBusy()) else { throw DeviceInitializationError.busy }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        // Any write/ACK uncertainty after this point may have changed the device.
        value = current; value.phase = .running; commit(value)
        try await session.start(hallRange: hallRange, timeout: remaining(deadline))
        while true {
            try Task.checkCancellation()
            let observation = try await session.poll(timeout: remaining(deadline))
            value = current; value.observation = observation; commit(value)
            // A requested range is not evidence of completion. Custom requests also
            // require an exact echo so an old bridge cannot silently ignore the value.
            if let echoed = observation.requestedHallRangeMillivolts {
                guard echoed == hallRange.millivolts else { throw DeviceInitializationError.invalidResponse }
            } else if hallRange != .default {
                throw DeviceInitializationError.invalidResponse
            }
            if try Self.completed(observation) { return }
            let wait = min(pollInterval, ContinuousClock.now.duration(to: deadline))
            guard wait > .zero else { throw DeviceInitializationError.timeout }
            try await Task.sleep(for: wait)
        }
    }

    private func remaining(_ deadline: ContinuousClock.Instant) throws -> Duration {
        let duration = ContinuousClock.now.duration(to: deadline)
        guard duration > .zero else { throw DeviceInitializationError.timeout }
        return min(.seconds(3), duration)
    }

    static func completed(_ status: DevicePairingStatus) throws -> Bool {
        if status.failure == .timeout { throw DeviceInitializationError.timeout }
        guard status.failure == .none, status.bridgeError == 0, status.result == "ESP_OK",
              status.state != .error else {
            throw DeviceInitializationError.deviceFailed(status.failure.rawValue + ": " + status.result)
        }
        if status.state == .complete {
            guard !status.active, status.rxConfirmed, status.txConfirmed else {
                throw DeviceInitializationError.invalidResponse
            }
            // Supported TX releases guarantee COMPLETE includes this attempt's
            // Hall VM write/readback in addition to both peers' pairing confirmation.
            return true
        }
        guard status.active, status.state == .running || status.state == .waitingForUSB else {
            throw DeviceInitializationError.invalidResponse
        }
        return false
    }

    private static func failure(_ error: any Error) -> DeviceInitializationError {
        if let error = error as? DeviceInitializationError { return error }
        if error is CancellationError { return .cancelled }
        if error as? DeviceFirmwareUpdateError == .busy { return .busy }
        if case ScreenFirmwareUpdateError.activationBlocked = error { return .unresolvedActivation }
        return .transport(error.localizedDescription)
    }

    private func commit(_ value: DeviceInitializationSnapshot) {
        guard value != current else { return }
        current = value
        for subscriber in subscribers.values { subscriber.yield(value) }
    }
    private func removeSubscriber(_ id: UUID) { subscribers[id] = nil }
}
