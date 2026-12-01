import Foundation
import SlashVibeDomain

public enum DeviceFirmwareWorkflowPhase: String, Codable, Sendable, Equatable {
    case idle, preparing, waitingForController, installing, succeeded, failed, outcomeUnknown
}

public struct DeviceFirmwareWorkflowSnapshot: Codable, Sendable, Equatable {
    public var operationID: UUID?
    public var plannedTargets: [DeviceFirmwareTarget] = []
    public var currentTarget: DeviceFirmwareTarget?
    public var completedTargets: [DeviceFirmwareTarget] = []
    public var alreadyCurrentTargets: [DeviceFirmwareTarget] = []
    /// Targets skipped because they were not present in this connection snapshot (TX not enumerated by P4, RX not answering, TX/RX read failure);
    /// unlike a failure: the batch continues with the remaining targets, installed targets are not rolled back, and skipped ends do not write back install records.
    public var unavailableTargets: [DeviceFirmwareTarget] = []
    public var phase: DeviceFirmwareWorkflowPhase = .idle
    public var currentUpdate: DeviceFirmwareUpdateSnapshot?
    public var failure: ScreenFirmwareUpdateFailure?
    /// Composition of the denominator of the byte-weighted unified progress: target → package byte count (P4 includes assets).
    /// Optional field: an old snapshot/journal from before remote distribution decodes as nil = no unified progress.
    public var packageByteWeights: [DeviceFirmwareTarget: Int64]?
    /// Bytes already downloaded to disk before each target starts transfer (≤ weight); the first half of the unified progress.
    public var downloadedBytesByTarget: [DeviceFirmwareTarget: Int64]?

    public init() {}
    public var isWorking: Bool {
        phase == .preparing || phase == .waitingForController || phase == .installing
    }

    /// Byte-weighted unified progress: the download and transfer phases each take half of the total planned package bytes;
    /// switching targets does not reset to zero (completed targets stay at full weight, the in-progress target counts by currentUpdate progress).
    /// When the weight is unknown (nil/empty) returns nil, and the presentation layer falls back to counting by target.
    public var unifiedProgress: Double? {
        guard let weights = packageByteWeights, !weights.isEmpty else { return nil }
        let totalBytes = weights.values.reduce(0, +)
        guard totalBytes > 0 else { return nil }
        var transferred: Int64 = 0
        for target in plannedTargets {
            let weight = weights[target] ?? 0
            if completedTargets.contains(target) {
                transferred += weight
            } else if target == currentTarget, let progress = currentUpdate?.progress {
                transferred += min(Int64(progress.completedByteCount), weight)
            }
        }
        let downloaded = (downloadedBytesByTarget ?? [:]).values.reduce(0, +)
        return Double(downloaded + transferred) / Double(totalBytes * 2)
    }
}

public struct ControllerUSBObservation: Codable, Sendable, Equatable {
    public let connected: Bool
    public let protocolReady: Bool
    public var isReady: Bool { connected && protocolReady }
    public init(connected: Bool, protocolReady: Bool) {
        self.connected = connected
        self.protocolReady = protocolReady
    }
}

public protocol ControllerUSBSource: Sendable {
    func checkControllerUSB() async throws -> ControllerUSBObservation
}

/// Light maintenance query on the inspection path: completes under the runtime write permit, creates no maintenance session and does not tear down the address 1 display
/// session; when a maintenance session is active during install, it is rejected with a busy-class error. Semantically separate from `ControllerUSBSource`
/// (used by the install workflow, going through the full maintenance session).
public protocol DeviceLightMaintenanceSource: Sendable {
    func queryRunningFirmwareVersion() async throws -> String
    func queryControllerUSBStatus() async throws -> ControllerUSBObservation
    func queryMicFirmwareStatus(target: DeviceFirmwareTarget) async throws -> MicFirmwareObservation
}

public enum ControllerUSBCheckError: Error, Sendable, Equatable, LocalizedError {
    case notConnected
    case timeout
    case unavailable(String)
    case invalidResponse
    public var errorDescription: String? {
        switch self {
        case .notConnected: "Connect the controller to P4 by USB/POGO. Keep USB connected throughout the update."
        case .timeout: "Controller USB connection was not ready before the deadline."
        case .unavailable(let reason): "Controller USB check unavailable: \(reason)"
        case .invalidResponse: "P4 returned an invalid controller USB status."
        }
    }
}

public enum DeviceFirmwareDisplayPhase: UInt32, Sendable {
    case hidden = 0, waitingForController = 1, transferring = 2, verifying = 3, succeeded = 4, failed = 5
}

public struct DeviceFirmwareDisplayState: Sendable {
    public let phase: DeviceFirmwareDisplayPhase
    public let target: DeviceFirmwareTarget?
    public let ordinal: Int
    public let total: Int
    public init(phase: DeviceFirmwareDisplayPhase, target: DeviceFirmwareTarget? = nil, ordinal: Int = 0, total: Int = 0) {
        self.phase = phase; self.target = target; self.ordinal = ordinal; self.total = total
    }
}

public protocol DeviceFirmwareWorkflowPresentationPort: Sendable {
    func presentFirmwareWorkflow(_ state: DeviceFirmwareDisplayState) async throws
}

public enum DeviceFirmwareDisplayError: Error, Sendable, Equatable, LocalizedError {
    case unsupported
    case transport(String)
    public var errorDescription: String? {
        switch self {
        case .unsupported: "P4 firmware does not support the unified OTA page. Update P4 before starting a multi-device update."
        case .transport(let reason): "Cannot update the P4 OTA page: \(reason)"
        }
    }
}

/// Domain-facing execution port; failures use DeviceFirmwareUpdateError and the target's domain errors.
public protocol DeviceFirmwareWorkflowPort: Sendable {
    func snapshot() async -> DeviceFirmwareUpdateSnapshot
    func status(target: DeviceFirmwareTarget) async throws -> DeviceFirmwareUpdateSnapshot
    func makeSnapshotStream() async -> AsyncStream<DeviceFirmwareUpdateSnapshot>
    /// files: the target's staged package (image and companion files); the workflow passes the package of the batch it is running.
    func preflight(target: DeviceFirmwareTarget, files: StagedDeviceFirmwareFiles) async throws -> DeviceFirmwareImageMetadata
    func inspect(target: DeviceFirmwareTarget, workflowID: UUID?) async throws -> DeviceFirmwareUpdateSnapshot
    func install(target: DeviceFirmwareTarget, files: StagedDeviceFirmwareFiles, workflowID: UUID?) async throws -> DeviceFirmwareUpdateSnapshot
    func reconcile(target: DeviceFirmwareTarget) async throws -> DeviceFirmwareUpdateSnapshot
    func resetFailedUpdate() async throws
}

public extension DeviceFirmwareWorkflowPort {
    func resetFailedUpdate() async throws {
        throw DeviceFirmwareUpdateError.invalidRequest("Failed update recovery is not supported.")
    }
}
