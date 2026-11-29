import Foundation

/// One device firmware release combination. Target omitted = this combination does not update that target; the order of the deviceSets list is the recommendation priority.
/// During the power-user edition the manifest carries no TX entry (skipping TX is implemented by ops; the client has no release-edition switch);
/// if the engineering environment includes a TX entry, the same client plans the TX update as usual.
/// For ownership and rules, see docs/modules/EmbeddedSystemIntegration/update-distribution.md.
public struct DeviceFirmwareReleaseSet: Sendable, Equatable, Codable {
    public let id: String
    public let minAppVersion: String?   // current App is below it → update the software first
    public let notesZh: String
    public let notesEn: String
    public let p4: P4FirmwareReleaseTarget?
    public let tx: TXFirmwareReleaseTarget?
    public let rx: RXFirmwareReleaseTarget?

    public init(id: String, minAppVersion: String?, notesZh: String, notesEn: String,
                p4: P4FirmwareReleaseTarget?, tx: TXFirmwareReleaseTarget?, rx: RXFirmwareReleaseTarget?) {
        self.id = id
        self.minAppVersion = minAppVersion
        self.notesZh = notesZh
        self.notesEn = notesEn
        self.p4 = p4
        self.tx = tx
        self.rx = rx
    }
}
