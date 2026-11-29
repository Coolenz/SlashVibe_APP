import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import SlashVibeDeviceClient

enum ScreenDebugComposition {
    /// Debug control plane handler: the CLI socket is served by the device runtime helper at a fixed path,
    /// and requests are delivered back to this handler via IPC; the socket host is in the helper.
    static func make(
        transport: any ScreenDebugTransport,
        provider: any FirmwareMaintenanceSessionStarter,
        firmwareCoordinator: ScreenFirmwareUpdateCoordinator
    ) -> ScreenDebugCoordinator {
        ScreenDebugCoordinator(
            port: DeviceRuntimeIPCDebugAdapter(transport: transport),
            shipping: { command in
                // Only arm changes TX state; status/query/cancel must remain usable for troubleshooting and recovery while Screen activation is pending
                // (see docs/modules/EmbeddedSystemIntegration/device-firmware-update.md "Shipping mode and local navigation commands").
                try await firmwareCoordinator.withPeripheralMaintenance(
                    requiresResolvedActivation: command == .arm
                ) {
                    let cdc = try await provider.acquireFirmwareUpdateSession()
                    let session = TXShippingCommandClient(session: cdc)
                    return try await session.perform(command)
                }
            }
        )
    }
}
