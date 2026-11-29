import Foundation

/// The result of one probe of a single endpoint. Link presence and version readability are two independent signals:
/// - `notConnected`: the link layer is unreachable. P4 = HostLink binding not ready; TX = the P4's USB Host
///   did not enumerate the controller; RX = the P4's relayed UART timed out or faulted.
/// - `connected(nil)`: the link is reachable, but the device did not report a parseable version (old firmware carries no version /
///   revision is 0). An unknown version does not block installation; whether there is outstanding debt is ruled by the local install record.
public enum DeviceFirmwareTargetProbe<Version: Sendable & Equatable>: Sendable, Equatable {
    case notConnected
    case connected(Version?)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var version: Version? {
        if case .connected(let version) = self { return version }
        return nil
    }
}

/// One connection snapshot of all three endpoints (taken once for the page check and once before install). Background arbitration does not probe the device and does not produce this type.
public struct DeviceFirmwareProbes: Sendable, Equatable {
    public let p4: DeviceFirmwareTargetProbe<P4FirmwareVersion>
    public let tx: DeviceFirmwareTargetProbe<TXFirmwareVersion>
    public let rx: DeviceFirmwareTargetProbe<RXFirmwareVersion>

    public init(
        p4: DeviceFirmwareTargetProbe<P4FirmwareVersion>,
        tx: DeviceFirmwareTargetProbe<TXFirmwareVersion>,
        rx: DeviceFirmwareTargetProbe<RXFirmwareVersion>
    ) {
        self.p4 = p4
        self.tx = tx
        self.rx = rx
    }

    /// P4 is the only endpoint directly connected to the Mac; when it is offline, TX/RX are physically unreachable.
    public static let screenOffline = DeviceFirmwareProbes(p4: .notConnected, tx: .notConnected, rx: .notConnected)

    /// The version reported this time (nil when not connected or not reported).
    public var reported: DeviceFirmwareReportedVersions {
        DeviceFirmwareReportedVersions(p4: p4.version, tx: tx.version, rx: rx.version)
    }

    public func isConnected(_ target: DeviceFirmwareTarget) -> Bool {
        switch target {
        case .p4: p4.isConnected
        case .tx: tx.isConnected
        case .rx: rx.isConnected
        }
    }
}
