import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct TXShippingCommandClient: Sendable {
    private let session: any FirmwareMaintenanceSession

    public init(session: any FirmwareMaintenanceSession) { self.session = session }

    public func perform(_ command: TXShippingCommand) async throws -> TXShippingStatus {
        let client = MicFirmwareMaintenanceSession(cdc: session, target: .tx)
        do {
            if command != .status { try await client.negotiate() }
            let status = try await client.shipping(command)
            await client.release()
            return status
        } catch {
            await client.release()
            throw error
        }
    }
}
