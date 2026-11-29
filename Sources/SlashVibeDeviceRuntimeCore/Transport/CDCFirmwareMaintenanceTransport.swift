import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public struct CDCFirmwareMaintenanceTransport: FirmwareMaintenanceSessionStarter,
    ScreenFirmwareDeviceInspector, ScreenFirmwareDeviceRestartPort, DeviceLightMaintenanceSource,
    @unchecked Sendable {
    private let transport: CDCTransport

    public init(transport: CDCTransport) { self.transport = transport }
    public func acquireFirmwareUpdateSession() async throws -> any FirmwareMaintenanceSession {
        try await transport.acquireFirmwareUpdateSession()
    }
    public func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        try await transport.inspectCurrentDevice()
    }
    public func queryRunningFirmwareVersion() async throws -> String {
        try await transport.queryRunningFirmwareVersion()
    }
    public func queryControllerUSBStatus() async throws -> ControllerUSBObservation {
        try await transport.queryControllerUSBStatus()
    }
    public func queryMicFirmwareStatus(target: DeviceFirmwareTarget) async throws -> MicFirmwareObservation {
        try await transport.queryMicFirmwareStatus(target: target)
    }
    public func restartCurrentDevice() async throws {
        try await transport.restartCurrentDevice()
    }
}
