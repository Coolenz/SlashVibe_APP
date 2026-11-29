import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor WirelessHallCalibrationCoordinator {
    private let screen: ScreenFirmwareUpdateCoordinator
    private let provider: any WirelessHallCalibrationSessionStarter
    private let validateActivation: @Sendable () async throws -> Void
    private let isVoiceBusy: @Sendable () async -> Bool
    private let timeout: Duration
    private let pollInterval: Duration
    private var activeOperation: WirelessHallOperation?
    private var mutationAttempted = false
    private var cancelRequested = false
    private var captureTask: Task<Void, Never>?
    private var captureStopRequested = false
    private var current = WirelessHallCalibrationSnapshot()
    private var subscribers: [UUID: AsyncStream<WirelessHallCalibrationSnapshot>.Continuation] = [:]

    public init(screen: ScreenFirmwareUpdateCoordinator, provider: any WirelessHallCalibrationSessionStarter,
                validateActivation: @escaping @Sendable () async throws -> Void,
                isVoiceBusy: @escaping @Sendable () async -> Bool,
                timeout: Duration = .seconds(35), pollInterval: Duration = .milliseconds(250)) {
        self.screen = screen; self.provider = provider; self.validateActivation = validateActivation
        self.isVoiceBusy = isVoiceBusy; self.timeout = timeout; self.pollInterval = pollInterval
    }

    public func snapshot() -> WirelessHallCalibrationSnapshot { current }
    public func makeSnapshotStream() -> AsyncStream<WirelessHallCalibrationSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation; continuation.yield(current)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }
    private func removeSubscriber(_ id: UUID) { subscribers[id] = nil }

    public func calibrate() async throws { try await execute(.start) }
    public func query() async throws { try await execute(.query) }
    public func configure(_ operation: WirelessHallOperation) async throws {
        switch operation {
        case .startRange(let value): guard value <= 3290 else { throw WirelessHallCalibrationError.invalidResponse }
        case .setRange(let value): guard (1...3290).contains(value) else { throw WirelessHallCalibrationError.invalidResponse }
        case .stream, .led: break
        default: throw WirelessHallCalibrationError.invalidResponse
        }
        try await execute(operation)
    }

    public func cancel() async throws {
        if activeOperation?.isStart == true {
            cancelRequested = true
            var value = current; value.phase = .cancelling; commit(value)
        } else {
            try await execute(.cancel)
        }
    }

    /// Bounded by WirelessHallCapture.Limits. No threshold is inferred.
    public func startCapture(seconds: Int = WirelessHallCapture.Limits.maxDurationSeconds) throws {
        guard activeOperation == nil else { throw WirelessHallCalibrationError.busy }
        guard (1...WirelessHallCapture.Limits.maxDurationSeconds).contains(seconds) else { throw WirelessHallCalibrationError.invalidResponse }
        activeOperation = .sample; captureStopRequested = false
        var value = current; value.capture = WirelessHallCapture(); value.capture?.active = true
        value.phase = .preparing; value.failure = nil; commit(value)
        captureTask = Task { await self.runCapture(seconds: seconds) }
    }
    public func stopCapture() async {
        captureStopRequested = true
        await captureTask?.value
    }
    public func markCondition(_ condition: WirelessHallCondition) throws {
        guard current.capture?.active == true else { throw WirelessHallCalibrationError.busy }
        var value = current; value.capture?.condition = condition; commit(value)
    }
    private func runCapture(seconds: Int) async {
        defer { activeOperation = nil; captureTask = nil }
        do {
            try await screen.withPeripheralMaintenance(requiresResolvedActivation: false) { [self] in
                try await validateActivation()
                guard !(await isVoiceBusy()) else { throw WirelessHallCalibrationError.busy }
                let session = try await provider.acquire()
                await captureWithSession(session, seconds: seconds)
                await session.release()
            }
        } catch {
            var value = current; value.failure = Self.failure(error); value.phase = .failed; commit(value)
        }
        var value = current; value.capture?.active = false; commit(value)
    }
    private func captureWithSession(_ session: any WirelessHallCalibrationSession, seconds: Int) async {
        var original: Bool?
        var settingAttempted = false
        var failure: WirelessHallCalibrationError?
        do {
            let before = try await session.request(.query, timeout: .seconds(3))
            guard let remote = before.remote else { throw WirelessHallCalibrationError.unsupported }
            original = remote.streamEnabled
            var value = current; value.capture?.originalStreamEnabled = original; commit(value)
            if !remote.streamEnabled {
                settingAttempted = true
                let enabled = try await session.request(.stream(true), timeout: .seconds(5))
                guard enabled.result == .ok, enabled.remote?.streamEnabled == true else {
                    throw WirelessHallCalibrationError.deviceRejected(enabled.result)
                }
            }
            value = current; value.phase = .running; commit(value)
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            var lastReceived: UInt32?
            while !captureStopRequested && ContinuousClock.now < deadline {
                let observation = try await session.request(.sample, timeout: .seconds(2))
                value = current
                value.capture?.streamInterrupted = observation.remote == nil
                value.capture?.stale = observation.remote.map { $0.ageMS > 240 || !$0.measurementValid } ?? true
                if let reading = observation.remote, reading.receivedMS != lastReceived {
                    guard (value.capture?.records.count ?? 0) < WirelessHallCapture.Limits.maxRecords else { throw WirelessHallCalibrationError.transport("Capture capacity exceeded") }
                    lastReceived = reading.receivedMS
                    value.observation = observation
                    let condition = value.capture?.condition ?? .transition
                    value.capture?.records.append(.init(hostReceivedAt: Date(), condition: condition, observation: observation))
                }
                commit(value)
                try await Task.sleep(for: .milliseconds(80))
            }
        } catch { failure = Self.failure(error) }
        if let original {
            do {
                if settingAttempted {
                    let restored = try await session.request(.stream(original), timeout: .seconds(5))
                    guard restored.result == .ok, restored.remote?.streamEnabled == original else {
                        throw WirelessHallCalibrationError.deviceRejected(restored.result)
                    }
                }
                var value = current; value.capture?.restorationConfirmed = true; commit(value)
            } catch { failure = Self.failure(error) }
        }
        var value = current; value.failure = failure
        value.phase = failure == nil ? .idle : settingAttempted ? .outcomeUnknown : .failed
        value.capture?.stale = true; commit(value)
    }

    private func execute(_ operation: WirelessHallOperation) async throws {
        guard activeOperation == nil else { throw WirelessHallCalibrationError.busy }
        activeOperation = operation; cancelRequested = false
        defer { activeOperation = nil; cancelRequested = false }
        var value = WirelessHallCalibrationSnapshot()
        value.capture = current.capture
        value.phase = operation == .query ? .checking : operation == .cancel ? .cancelling : .preparing
        commit(value)
        mutationAttempted = false
        do {
            try await screen.withPeripheralMaintenance(requiresResolvedActivation: false) { [self] in
                try await validateActivation()
                guard !(await isVoiceBusy()) else { throw WirelessHallCalibrationError.busy }
                let session = try await provider.acquire()
                do {
                    try Task.checkCancellation()
                    try await perform(operation, session: session)
                    await session.release()
                } catch {
                    await session.release(); throw error
                }
            }
        } catch {
            value = current; value.failure = Self.failure(error)
            value.phase = mutationAttempted ? .outcomeUnknown : .failed
            commit(value)
        }
    }

    private func perform(_ operation: WirelessHallOperation, session: any WirelessHallCalibrationSession) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        if operation == .query {
            let observation = try await session.request(.query, timeout: remaining(deadline))
            var value = current; value.observation = observation; value.phase = .idle; commit(value)
            return
        }
        if operation == .cancel {
            mutationAttempted = true
            try await sendCancel(session, deadline: deadline)
            return
        }
        if !operation.isStart {
            mutationAttempted = true
            let observation = try await session.request(operation, timeout: .seconds(5))
            guard observation.result == .ok else { throw WirelessHallCalibrationError.deviceRejected(observation.result) }
            guard let remote = observation.remote else { throw WirelessHallCalibrationError.unsupported }
            switch operation {
            case .setRange(let value): guard remote.rangeMV == value else { throw WirelessHallCalibrationError.invalidResponse }
            case .stream(let value): guard remote.streamEnabled == value else { throw WirelessHallCalibrationError.invalidResponse }
            case .led(let value): guard remote.ledEnabled == value else { throw WirelessHallCalibrationError.invalidResponse }
            default: throw WirelessHallCalibrationError.invalidResponse
            }
            finish(.settingsSaved, observation: observation); return
        }
        let before = try await session.request(.query, timeout: remaining(deadline))
        guard before.state != .disabled else { throw WirelessHallCalibrationError.unsupported }
        guard !before.isActive else { throw WirelessHallCalibrationError.busy }
        guard !(await isVoiceBusy()) else { throw WirelessHallCalibrationError.busy }
        try Task.checkCancellation()
        if cancelRequested { finish(.cancelled, observation: before); return }
        var value = current; value.phase = .running; commit(value)
        mutationAttempted = true
        let start: WirelessHallOperation
        if operation == .start, let range = before.remote?.rangeMV {
            guard (1...3290).contains(range) else { throw WirelessHallCalibrationError.invalidResponse }
            start = .startRange(range)
        } else { start = operation }
        var observation = try await session.request(start, timeout: min(.seconds(5), ContinuousClock.now.duration(to: deadline)))
        guard observation.isActive, observation.result == .ok else {
            throw observation.result == .ok ? WirelessHallCalibrationError.invalidResponse : .deviceRejected(observation.result)
        }
        while true {
            try Task.checkCancellation()
            value = current; value.observation = observation; commit(value)
            guard observation.result == .ok else { throw WirelessHallCalibrationError.deviceRejected(observation.result) }
            if observation.state == .ready {
                guard observation.calibrated else { throw WirelessHallCalibrationError.invalidResponse }
                finish(.succeeded, observation: observation); return
            }
            guard observation.isActive else { throw WirelessHallCalibrationError.invalidResponse }
            if cancelRequested { try await sendCancel(session, deadline: deadline); return }
            let delay = min(pollInterval, ContinuousClock.now.duration(to: deadline))
            guard delay > .zero else { throw WirelessHallCalibrationError.timeout }
            try await Task.sleep(for: delay)
            if cancelRequested { try await sendCancel(session, deadline: deadline); return }
            observation = try await session.request(.query, timeout: remaining(deadline))
        }
    }

    private func sendCancel(_ session: any WirelessHallCalibrationSession, deadline: ContinuousClock.Instant) async throws {
        let observation = try await session.request(.cancel, timeout: remaining(deadline))
        guard observation.result == .ok || observation.result == .cancelled else {
            throw WirelessHallCalibrationError.deviceRejected(observation.result)
        }
        guard observation.state == .idle || observation.state == .ready else {
            throw WirelessHallCalibrationError.invalidResponse
        }
        // Cancellation can arrive after VM save. An inactive reply confirms only
        // that cancellation was handled, never that saved calibration rolled back.
        finish(.cancelled, observation: observation)
    }

    private func finish(_ phase: WirelessHallCalibrationSnapshot.Phase, observation: WirelessHallObservation) {
        var value = current; value.phase = phase; value.observation = observation; commit(value)
    }
    private func remaining(_ deadline: ContinuousClock.Instant) throws -> Duration {
        let duration = ContinuousClock.now.duration(to: deadline)
        guard duration > .zero else { throw WirelessHallCalibrationError.timeout }
        return min(.seconds(3), duration)
    }
    private static func failure(_ error: any Error) -> WirelessHallCalibrationError {
        if let error = error as? WirelessHallCalibrationError { return error }
        if error as? DeviceFirmwareUpdateError == .busy { return .busy }
        if case ScreenFirmwareUpdateError.activationBlocked = error { return .unresolvedActivation }
        return .transport(error.localizedDescription)
    }
    private func commit(_ value: WirelessHallCalibrationSnapshot) {
        guard current != value else { return }
        current = value
        for subscriber in subscribers.values { subscriber.yield(value) }
    }
}
