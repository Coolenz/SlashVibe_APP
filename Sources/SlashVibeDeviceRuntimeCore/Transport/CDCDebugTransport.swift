import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public struct CDCDebugTransport: ScreenDebugTransport, @unchecked Sendable {
    public func queryRunningFirmwareHealth() async throws -> ScreenFirmwareHealthSnapshot {
        try await transport.queryRunningFirmwareHealth()
    }

    public func queryRunningFirmwareVersion() async throws -> String {
        try await transport.queryRunningFirmwareVersion()
    }

    public func readTXBattery() async throws -> TXBatteryObservation {
        try await transport.readTXBattery()
    }

    private let transport: CDCTransport

    public init(transport: CDCTransport) { self.transport = transport }
    public func sendInputCommand(_ input: ScreenInputEventKind) async throws {
        try await transport.sendInputCommand(input)
    }
    public func inspectScreenDebug() async throws -> ScreenDebugInspection {
        try await transport.inspectScreenDebug()
    }
}
