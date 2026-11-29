import Foundation

public protocol ScreenFirmwareDeviceInspector: Sendable {
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation
    /// Single version query at address 2: does not create a maintenance session or send a diagnostic text batch, separate from the full inspection.
    func queryRunningFirmwareVersion() async throws -> String
}

public protocol ScreenFirmwareDeviceRestartPort: Sendable {
    func restartCurrentDevice() async throws
}

public enum ScreenFirmwareDeviceRestartError: Error, Sendable, Equatable, LocalizedError {
    case deviceNotReady
    case maintenanceActive
    case operationAlreadyInProgress
    case responseTimeout
    case bindingChanged
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .deviceNotReady:
            "Screen restart requires a ready HostLink binding."
        case .maintenanceActive:
            "Screen restart is unavailable while CDC maintenance is active."
        case .operationAlreadyInProgress:
            "A Screen firmware control operation is already in progress."
        case .responseTimeout:
            "Screen did not acknowledge the restart request before the deadline."
        case .bindingChanged:
            "The Screen HostLink binding changed before restart was acknowledged."
        case .writeFailed(let detail):
            "Screen restart request failed: \(detail)"
        }
    }
}

/// Read-only device evidence for the current Screen binding.
/// `observation` comes from the HostLink inspection response; the remaining fields are derived only from the same
/// binding's Endpoint snapshot. Inspection does not acquire an OTA lease and does not
/// represent a HostLink lease or a rendered ACK.
public struct ScreenFirmwareDeviceInspection: Codable, Sendable, Equatable {
    public let observation: ScreenFirmwareDeviceObservation
    public let deviceIdentity: DeviceInstanceIdentity?
    public let endpointStatus: DeviceEndpointStatus?

    public init(
        observation: ScreenFirmwareDeviceObservation,
        deviceIdentity: DeviceInstanceIdentity?,
        endpointStatus: DeviceEndpointStatus?
    ) {
        self.observation = observation
        self.deviceIdentity = deviceIdentity
        self.endpointStatus = endpointStatus
    }
}

public enum ScreenFirmwareDeviceInspectionError: Error, Sendable, Equatable, LocalizedError {
    case deviceNotReady
    case maintenanceActive
    case inspectionAlreadyInProgress
    case responseTimeout
    case bindingChanged
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .deviceNotReady:
            "Screen firmware inspection requires a ready HostLink binding."
        case .maintenanceActive:
            "Screen firmware inspection is unavailable while CDC maintenance is active."
        case .inspectionAlreadyInProgress:
            "A Screen firmware inspection is already in progress."
        case .responseTimeout:
            "Screen firmware inspection did not receive complete device evidence before the deadline."
        case .bindingChanged:
            "The Screen HostLink binding changed during firmware inspection."
        case .writeFailed(let detail):
            "Screen firmware inspection request failed: \(detail)"
        }
    }
}
