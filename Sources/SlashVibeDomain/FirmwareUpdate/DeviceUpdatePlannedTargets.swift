import Foundation

/// The set of targets in the plan (unordered). Execution order is physical-constraint knowledge of the existing executor
/// (tx → rx → p4: TX/RX need P4→TX Pogo/USB READY, and P4 restarts the tunnel host so it goes last),
/// which the planner does not redefine.
public struct DeviceUpdatePlannedTargets: Sendable, Equatable {
    public let p4: P4FirmwareReleaseTarget?
    public let tx: TXFirmwareReleaseTarget?
    public let rx: RXFirmwareReleaseTarget?

    public init(p4: P4FirmwareReleaseTarget?, tx: TXFirmwareReleaseTarget?, rx: RXFirmwareReleaseTarget?) {
        self.p4 = p4
        self.tx = tx
        self.rx = rx
    }

    public var isEmpty: Bool { p4 == nil && tx == nil && rx == nil }

    /// Targets in the plan listed in execution order (tx → rx → p4).
    public var present: [DeviceFirmwareTarget] {
        [.tx, .rx, .p4].filter { target in
            switch target {
            case .tx: tx != nil
            case .rx: rx != nil
            case .p4: p4 != nil
            }
        }
    }

    /// Total bytes of packages in the plan (P4 includes assets) — the denominator for unified progress and staging progress.
    public var totalPackageBytes: Int64 {
        var total: Int64 = 0
        if let p4 { total += p4.package.sizeBytes + (p4.assets?.sizeBytes ?? 0) }
        if let tx { total += tx.package.sizeBytes }
        if let rx { total += rx.package.sizeBytes }
        return total
    }
}
