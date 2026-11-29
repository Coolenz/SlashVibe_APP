import Foundation

/// Minimal CDC capability required by the debug socket adapter.
public protocol ScreenDebugTransport: TXBatterySource, Sendable {
    func queryRunningFirmwareHealth() async throws -> ScreenFirmwareHealthSnapshot
    func queryRunningFirmwareVersion() async throws -> String
    func sendInputCommand(_ input: ScreenInputEventKind) async throws
    func inspectScreenDebug() async throws -> ScreenDebugInspection
}
