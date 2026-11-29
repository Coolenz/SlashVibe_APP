import Foundation

/// Versions of the three endpoints, each optional. The same shape carries two sources:
/// - Reported version: from this probe; nil = not connected, or the device did not report a parseable version;
/// - Local install record: from install-success writeback and calibration against the reported version; nil = this Mac has no record for that endpoint.
/// P4 is parsed from the version string checked by HostLink (SVDBG:ID); TX/RX are unpacked from the revision of OTA QUERY.
public struct DeviceFirmwareReportedVersions: Sendable, Equatable {
    public let p4: P4FirmwareVersion?
    public let tx: TXFirmwareVersion?
    public let rx: RXFirmwareVersion?

    public init(p4: P4FirmwareVersion?, tx: TXFirmwareVersion?, rx: RXFirmwareVersion?) {
        self.p4 = p4
        self.tx = tx
        self.rx = rx
    }

    public static let none = DeviceFirmwareReportedVersions(p4: nil, tx: nil, rx: nil)
}
