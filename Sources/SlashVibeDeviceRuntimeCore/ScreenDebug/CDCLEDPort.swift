import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Uses the App's existing CDC reader and serial writer; does not create a maintenance session or extra serial port.
public struct CDCLEDPort: ScreenLEDPort {
    private let transport: CDCTransport

    public init(transport: CDCTransport) { self.transport = transport }

    public func requestLED(enabled: Bool?) async throws -> ScreenLEDObservation {
        do {
            return try await transport.requestBoardLED(enabled: enabled)
        } catch let error as ScreenLEDError {
            throw error
        } catch is CancellationError {
            throw ScreenLEDError.cancelled
        } catch let error as CDCTransportError {
            switch error {
            case .runtimeSuspended, .maintenanceSessionBusy:
                throw ScreenLEDError.busy
            case .notConnected, .staleWrite, .maintenanceSessionReleased:
                throw ScreenLEDError.disconnected
            default:
                throw ScreenLEDError.transportFailure(error.localizedDescription)
            }
        } catch {
            throw ScreenLEDError.transportFailure(error.localizedDescription)
        }
    }
}
