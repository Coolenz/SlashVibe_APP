import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct DeviceRuntimeIPCDebugAdapter: ScreenDebugCommandPort {
    private let transport: any ScreenDebugTransport

    public init(transport: any ScreenDebugTransport) { self.transport = transport }

    public func sendDebugInput(_ input: ScreenInputEventKind) async throws {
        do {
            try await transport.sendInputCommand(input)
        } catch {
            throw map(error)
        }
    }

    public func queryRunningFirmwareHealth() async throws -> ScreenFirmwareHealthSnapshot {
        do { return try await transport.queryRunningFirmwareHealth() }
        catch { throw map(error) }
    }

    public func queryRunningFirmwareVersion() async throws -> String {
        do { return try await transport.queryRunningFirmwareVersion() }
        catch { throw map(error) }
    }

    public func readTXBattery() async throws -> TXBatteryObservation {
        do { return try await transport.readTXBattery() }
        catch { throw map(error) }
    }

    public func inspectScreenDebug() async throws -> ScreenDebugInspection {
        do {
            return try await transport.inspectScreenDebug()
        } catch {
            throw map(error)
        }
    }

    /// Device-side errors are delivered across the wire with the case name as domainTag (see "Domain error forwarding" in
    /// `DeviceRuntimeIPCGlue`), mapped by tag, without depending on the device module's error types.
    private func map(_ error: any Error) -> ScreenDebugCommandError {
        if let error = error as? DeviceRuntimeIPCConnectionError,
           case let .ipc(_, tag, _) = error {
            switch tag {
            case "runtimeSuspended", "maintenanceActive":
                return .runtimeSuspended
            case "unsupportedCapability":
                return .unsupportedCapability
            case "notConnected", "deviceNotReady", "unavailable":
                return .unavailable
            default:
                break
            }
        }
        switch error {
        case ScreenFirmwareDeviceInspectionError.maintenanceActive:
            return .runtimeSuspended
        case ScreenFirmwareDeviceInspectionError.deviceNotReady:
            return .unavailable
        default:
            return .failed(error.localizedDescription)
        }
    }
}
