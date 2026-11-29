import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Artifact binding and identity digests depend on the on-disk artifact validator (`ScreenUIAssetImageInspector`) and
/// SHA-256, so they live in the host-app DeviceClient; the descriptor layout lives in SlashVibeDeviceProtocols' own
/// `ScreenUIResourceBundleCodec`.
extension ScreenUIResourceBundleCodec {
    public static func beginPayload(image: ScreenFirmwareImageArtifact, assets: ScreenUIAssetArtifact,
                                    profile: String) throws -> Data {
        guard image.contents.count > 0, image.contents.count <= appMaximum,
              image.metadata.byteCount == image.contents.count,
              image.metadata.projectName == "lvgl_demo_v9",
              image.contents.count >= 208,
              let elf = image.metadata.elfSHA256,
              try digest(elf) == image.contents[176..<208],
              try digest(image.metadata.sha256) == Data(SHA256.hash(data: image.contents)),
              try ScreenUIAssetImageInspector.validate(assets.contents).metadata == assets.metadata else {
            throw ScreenUIAssetError.invalidArtifact("bundle contents and inspected identities differ")
        }
        return try descriptor(image: image.metadata, assets: assets.metadata, profile: profile)
    }

    public static func identity(resourceBytes: Int, payload: Data) -> String {
        var material = Data(repeating: 0, count: 4)
        Self.putUInt32(UInt32(resourceBytes), into: &material, at: 0)
        material.append(payload)
        return ScreenUIAssetImageInspector.hex(SHA256.hash(data: material))
    }

    private static func putUInt32(_ value: UInt32, into data: inout Data, at offset: Int) {
        for index in 0..<4 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
}
