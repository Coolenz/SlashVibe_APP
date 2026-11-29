import Foundation
import SlashVibeDomain

/// The 192-byte descriptor the UI resource bundle submits in `resourceBegin` at address 5.
/// Layout version ui-assets-ota-v1;
/// Firmware: `usb_ui_assets_ota_begin` in `usb_ui_assets_ota.c`.
public enum ScreenUIResourceBundleCodec {
    public static let descriptorLength = 192
    public static let layout = "c689c2bb91d1bd2692503275fdc3a7eb9c0dba9a3af864ac8dd4354367905bba"
    public static let appMaximum = 0x300000
    public static let assetsMaximum = 0x380000

    public static let profiles: Set<String> = ["real_v4_boe_3_97_no_small", "real_v6_boe_3_97_no_small"]

    public static func descriptor(image: ScreenFirmwareImageMetadata, assets: ScreenUIAssetMetadata,
                                  profile: String) throws -> Data {
        guard (1...appMaximum).contains(image.byteCount), (1...assetsMaximum).contains(assets.byteCount),
              assets.schema == 1, (1...15).contains(assets.packVersion.utf8.count),
              assets.packVersion.utf8.allSatisfy({ (0x21...0x7e).contains($0) }),
              profiles.contains(profile),
              let elf = image.elfSHA256 else { throw ScreenUIAssetError.invalidArtifact("bundle descriptor") }
        var payload = Data(repeating: 0, count: descriptorLength)
        payload.replaceSubrange(0..<4, with: "SVUB".utf8)
        payload[4] = 1
        putUInt32(UInt32(image.byteCount), into: &payload, at: 8)
        putUInt32(1, into: &payload, at: 12)
        payload.replaceSubrange(16..<48, with: try digest(image.sha256))
        payload.replaceSubrange(48..<80, with: try digest(elf))
        payload.replaceSubrange(80..<112, with: try digest(assets.sha256))
        payload.replaceSubrange(112..<144, with: try digest(layout))
        payload.replaceSubrange(144..<(144 + profile.utf8.count), with: profile.utf8)
        payload.replaceSubrange(176..<(176 + assets.packVersion.utf8.count), with: assets.packVersion.utf8)
        return payload
    }

    public static func digest(_ value: String) throws -> Data {
        guard value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw ScreenUIAssetError.invalidArtifact("invalid SHA-256")
        }
        var data = Data()
        var index = value.startIndex
        for _ in 0..<32 {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else {
                throw ScreenUIAssetError.invalidArtifact("invalid SHA-256")
            }
            data.append(byte)
            index = next
        }
        return data
    }

    private static func putUInt32(_ value: UInt32, into data: inout Data, at offset: Int) {
        for index in 0..<4 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
}
