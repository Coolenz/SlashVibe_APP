import Foundation

public enum USBFirmwareInspectionError: Error, Equatable, Sendable {
    /// The reply is a valid control message, but not what this query should return.
    case malformed
}

/// The ok members of `diag.firmware.read`.
/// Firmware: `sv_ctl1_firmware` in `components/sv_hostlink/src/control/discovery.c`.
public struct USBFirmwareIdentity: Equatable, Sendable {
    public let version: String
    public let idf: String
    /// ELF SHA-256 of the running application, 64 lowercase hexadecimal characters.
    public let elfSHA256: String

    public init(fields: [String: PluginLinkJSON]) throws {
        guard let version = fields.inspectionText("version"),
              let idf = fields.inspectionText("idf"),
              let elfSHA256 = fields.inspectionText("sha256"),
              ScreenDebugLineParser.validDigest(elfSHA256) != nil else {
            throw USBFirmwareInspectionError.malformed
        }
        self.version = version
        self.idf = idf
        self.elfSHA256 = elfSHA256
    }
}

/// The ok members of `maint.ota.inspect`.
/// Firmware: `sv_ctl1_ota_inspect` in `components/sv_hostlink/src/control/ota_inspect.c`;
/// the standalone Recovery registers the same handler.
public struct USBOTAInspection: Equatable, Sendable {
    public let version: String
    public let applicationName: String
    /// Partition label, such as `ota_1`, `factory`.
    public let runningPartition: String
    public let configuredPartition: String
    /// One of `factory`, `new`, `pending_verify`, `valid`, `invalid`, `aborted`, `undefined`, `unknown`.
    public let health: String
    public let pendingVerify: Bool
    public let recovered: Bool
    /// When there is no partition judged invalid the device replies `"-"`, recorded here as nil.
    public let lastInvalidPartition: String?

    public init(fields: [String: PluginLinkJSON]) throws {
        guard let version = fields.inspectionText("version"),
              let applicationName = fields.inspectionText("app"),
              let runningPartition = fields.inspectionText("running"),
              let configuredPartition = fields.inspectionText("configured"),
              let health = fields.inspectionText("health"),
              case .bool(let pendingVerify)? = fields["pending_verify"],
              case .bool(let recovered)? = fields["recovered"],
              let lastInvalid = fields.inspectionText("last_invalid") else {
            throw USBFirmwareInspectionError.malformed
        }
        self.version = version
        self.applicationName = applicationName
        self.runningPartition = runningPartition
        self.configuredPartition = configuredPartition
        self.health = health
        self.pendingVerify = pendingVerify
        self.recovered = recovered
        self.lastInvalidPartition = lastInvalid == "-" ? nil : lastInvalid
    }

    /// This query does not report the OTA active flag, so `otaActive` is nil.
    public var deviceHealth: ScreenFirmwareDeviceHealth {
        ScreenFirmwareDeviceHealth(
            state: health,
            pendingVerify: pendingVerify,
            otaActive: nil,
            recovered: recovered,
            lastInvalidPartition: lastInvalidPartition
        )
    }
}

private extension Dictionary where Key == String, Value == PluginLinkJSON {
    func inspectionText(_ key: String) -> String? {
        guard case .string(let value)? = self[key], !value.isEmpty else { return nil }
        return value
    }
}
