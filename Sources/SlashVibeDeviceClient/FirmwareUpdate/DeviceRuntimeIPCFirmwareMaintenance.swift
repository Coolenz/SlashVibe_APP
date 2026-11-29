import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Short, serialized maintenance exchanges on the application's existing CDC owner.
public struct DeviceRuntimeIPCFirmwareMaintenance: ControllerUSBSource, DeviceFirmwareWorkflowPresentationPort {
    private let provider: any FirmwareMaintenanceSessionStarter
    public init(provider: any FirmwareMaintenanceSessionStarter) { self.provider = provider }

    public func checkControllerUSB() async throws -> ControllerUSBObservation {
        do {
            let cdc = try await provider.acquireFirmwareUpdateSession()
            let session = MicFirmwareMaintenanceSession(cdc: cdc, target: .tx, commandTimeout: .seconds(3))
            do { let result = try await session.readControllerUSB(); await session.release(); return result }
            catch { await session.release(); throw error }
        } catch is CancellationError { throw CancellationError() }
        catch let error as ControllerUSBCheckError { throw error }
        catch MicFirmwareTransportError.timeout { throw ControllerUSBCheckError.timeout }
        catch { throw ControllerUSBCheckError.unavailable(error.localizedDescription) }
    }

    public func presentFirmwareWorkflow(_ state: DeviceFirmwareDisplayState) async throws {
        do {
            let cdc = try await provider.acquireFirmwareUpdateSession()
            let session = MicFirmwareMaintenanceSession(cdc: cdc, target: .tx, commandTimeout: .seconds(3))
            do { try await session.showWorkflow(state); await session.release() }
            catch { await session.release(); throw error }
        } catch is CancellationError { throw CancellationError() }
        catch let error as DeviceFirmwareDisplayError { throw error }
        catch { throw DeviceFirmwareDisplayError.transport(error.localizedDescription) }
    }
}
