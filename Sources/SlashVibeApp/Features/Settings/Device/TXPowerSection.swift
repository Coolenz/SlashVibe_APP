import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

struct TXPowerSection: View {
    @ObservedObject var coordinator: TXPowerCoordinator

    var body: some View {
        SectionLabel(title: L10n.AppDevice.txPowerTitle, topSpacingAmount: 24, bottomSpacing: 16)
        ConfigCard {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: coordinator.snapshot.power?.isCharging == true ? "battery.100.bolt" : "battery.100")
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(statusText)
                        .font(Typography.body(.medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    if let power = coordinator.snapshot.power {
                        let details = powerDetails(power)
                        if !details.isEmpty {
                            Text(details.joined(separator: " · "))
                                .font(Typography.caption())
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                    }
                }
                Spacer()
            }
            .padding(.vertical, SettingsChrome.rowVerticalPadding)
        }
        .task { await coordinator.load() }
    }

    private var statusText: String { coordinator.snapshot.localizedStatus }

    private func powerDetails(_ power: USBTXBattery) -> [String] {
        if power.isCharging { return [L10n.AppDevice.txPowerCharging] }
        if power.hasExternalPower { return [L10n.AppDevice.txPowerExternal] }
        return []
    }
}

/// Compact, live battery readout beside the Dashboard's device icon.
struct TXPowerIndicator: View {
    @ObservedObject var coordinator: TXPowerCoordinator

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: batterySymbol)
                .font(Typography.symbol(.body))
                .accessibilityHidden(true)
            Text(coordinator.snapshot.power?.percent.map { "\($0)%" } ?? "—")
                .monospacedDigit()
        }
        .foregroundStyle(foreground)
        .fixedSize()
        .help(coordinator.snapshot.localizedStatus + (coordinator.snapshot.power?.isCharging == true ? " · " + L10n.AppDevice.txPowerCharging : ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.AppDevice.txPowerTitle)
        .accessibilityValue(coordinator.snapshot.localizedStatus)
        .task {
            // The device announces only changes, and an announcement sent while the binding was
            // not ready or maintenance was running is not repeated. Re-read a missing or expired
            // sample; never keep stale charging data visible.
            await coordinator.load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if coordinator.snapshot.state != .available {
                    await coordinator.load()
                }
            }
        }
    }

    private var foreground: Color {
        coordinator.snapshot.power == nil ? Theme.Colors.textMuted : Theme.Colors.textPrimary
    }

    private var batterySymbol: String {
        // An unread level is not an empty battery: neutral outline plus "—".
        guard let power = coordinator.snapshot.power, let percent = power.percent else { return "battery.100" }
        if power.isCharging { return "battery.100.bolt" }
        switch percent {
        case 0..<13: return "battery.0percent"
        case 13..<38: return "battery.25percent"
        case 38..<63: return "battery.50percent"
        case 63..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

private extension TXPowerSnapshot {
    var localizedStatus: String {
        switch state {
        case .available:
            guard let percent = power?.percent else { preconditionFailure("Missing TX power") }
            return "\(percent)%"
        case .unknown: return L10n.AppDevice.txPowerUnknown
        case .invalid: return L10n.AppDevice.txPowerInvalid
        case .stale: return L10n.AppDevice.txPowerStale
        case .disconnected: return L10n.AppDevice.txPowerDisconnected
        case .paused: return L10n.AppDevice.txPowerPaused
        case .unavailable: return L10n.AppDevice.txPowerUnavailable
        case .queryFailed: return L10n.AppDevice.txPowerQueryFailed
        }
    }

}
