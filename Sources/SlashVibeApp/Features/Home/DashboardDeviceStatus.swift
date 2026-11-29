import SlashVibeApplication
import SwiftUI

/// Observe controller reports here so battery/connection updates do not refresh
/// the Dashboard's records and usage cards through AppServices.
struct DashboardDeviceStatus: View {
    @ObservedObject var device: DisplayCoordinator
    @ObservedObject var power: TXPowerCoordinator

    /// Design mock V2MainNoDevice: when not connected, no battery is shown and the status text is gray.
    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            if isConnected { TXPowerIndicator(coordinator: power) }
            SVIcon(asset: "NightDevice", size: nightScaled(16))
            SVBrandSlash(position: .device)
            Text(title)
                .foregroundStyle(needsControllerCheck ? Theme.Colors.error
                                 : isConnected ? Theme.Colors.textPrimary : Theme.Colors.textMuted)
                .fixedSize()
        }
    }

    private var isConnected: Bool { device.connectionState.phase == .ready }

    /// The loopback endpoint is a simulated device: it has no controller to inspect.
    private var isSimulated: Bool { device.connectionState.isLoopback }

    private var needsControllerCheck: Bool {
        !isSimulated &&
            device.connectionState.phase == .ready &&
            !power.hasVerifiedDeviceCommunication && power.snapshot.state != .paused
    }

    private var title: String {
        guard device.connectionState.phase == .ready else { return AppCopy.dashboardDisconnected }
        if isSimulated { return AppCopy.dashboardSimulatedDevice }
        if power.hasVerifiedDeviceCommunication { return CreatorCopy.connected }
        if power.snapshot.state == .paused { return CreatorCopy.checkingDevice }
        return CreatorCopy.checkController
    }
}
