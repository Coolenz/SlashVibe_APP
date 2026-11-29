import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

enum CDCFirmwareMaintenancePublication: Equatable {
    case enqueued
    case dropped
    case terminated
}

final class CDCFirmwareMaintenanceReservation: @unchecked Sendable {
    let id: UUID
    let lifecycleEpoch: UInt64
    let ownershipEpoch: UInt64
    let expectedPath: String
    let events: AsyncStream<FirmwareMaintenanceSessionEvent>

    private let continuation: AsyncStream<FirmwareMaintenanceSessionEvent>.Continuation
    private let lock = NSLock()
    private var terminal = false
    private var terminalTransitionClaimed = false

    init(
        id: UUID,
        lifecycleEpoch: UInt64,
        ownershipEpoch: UInt64,
        expectedPath: String
    ) {
        self.id = id
        self.lifecycleEpoch = lifecycleEpoch
        self.ownershipEpoch = ownershipEpoch
        self.expectedPath = expectedPath
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(256))
    }

    @discardableResult
    func publish(_ event: FirmwareMaintenanceSessionEvent) -> CDCFirmwareMaintenancePublication {
        lock.lock()
        defer { lock.unlock() }
        guard !terminal else { return .terminated }
        switch continuation.yield(event) {
        case .enqueued:
            return .enqueued
        case .dropped:
            terminal = true
            continuation.finish()
            return .dropped
        case .terminated:
            terminal = true
            return .terminated
        @unknown default:
            return .terminated
        }
    }

    func finish() {
        lock.withLock {
            terminal = true
            continuation.finish()
        }
    }

    var isTerminal: Bool {
        lock.withLock { terminal }
    }

    func claimTerminalTransition() -> Bool {
        lock.withLock {
            guard terminal, !terminalTransitionClaimed else { return false }
            terminalTransitionClaimed = true
            return true
        }
    }
}

// Mutated only while CDCTransport holds its state lock.
struct CDCFirmwareMaintenanceState {
    private(set) var reservation: CDCFirmwareMaintenanceReservation?
    private(set) var ownershipLease: POSIXCDCPortOwnershipLease?

    var isActive: Bool { reservation != nil }

    func matches(reservationID: UUID?) -> Bool {
        reservation?.id == reservationID
    }

    func reservation(matching reservationID: UUID) -> CDCFirmwareMaintenanceReservation? {
        guard reservation?.id == reservationID else { return nil }
        return reservation
    }

    mutating func activate(_ reservation: CDCFirmwareMaintenanceReservation) -> Bool {
        guard self.reservation == nil else { return false }
        self.reservation = reservation
        return true
    }

    mutating func attachOwnershipLease(_ lease: POSIXCDCPortOwnershipLease) {
        precondition(reservation != nil, "CDC maintenance lease requires an active reservation.")
        precondition(ownershipLease == nil, "CDC maintenance lease was already attached.")
        ownershipLease = lease
    }

    mutating func remove(
        reservationID: UUID
    ) -> (reservation: CDCFirmwareMaintenanceReservation, ownershipLease: POSIXCDCPortOwnershipLease?)? {
        guard let reservation, reservation.id == reservationID else { return nil }
        let removed = (reservation, ownershipLease)
        self.reservation = nil
        ownershipLease = nil
        return removed
    }

    mutating func reset() -> (
        reservation: CDCFirmwareMaintenanceReservation?,
        ownershipLease: POSIXCDCPortOwnershipLease?
    ) {
        let removed = (reservation, ownershipLease)
        reservation = nil
        ownershipLease = nil
        return removed
    }
}
