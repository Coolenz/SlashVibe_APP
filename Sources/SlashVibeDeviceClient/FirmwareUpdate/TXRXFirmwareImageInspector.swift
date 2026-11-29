import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct TXRXFirmwareImageInspector: MicFirmwareImageInspector {
    public init() {}

    public func inspect(target: DeviceFirmwareTarget, imageURL: URL, manifestURL: URL?) throws -> MicFirmwareArtifact {
        do {
            guard target != .p4 else { throw MicFirmwareImageError.invalid("TX or RX target required") }
            let image = try Self.readRegularFile(imageURL, maximum: 1004 * 1024)
            let manifestData = try Self.readRegularFile(
                manifestURL ?? URL(fileURLWithPath: imageURL.path + ".manifest.json"), maximum: 64 * 1024)
            let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
            let limit: Int
            switch (target, manifest.productID, manifest.protocolName) {
            case (.tx, "AW366TX", "sv-tx-usb-ota-v1"): limit = 232 * 1024
            case (.tx, "AC710TX", "sv-tx-usb-ota-v1"): limit = 1004 * 1024
            case (.rx, "AC710RX", "sv-rx-uart-ota-v1"): limit = 0xFB000
            default: throw MicFirmwareImageError.invalid("target / product_id / protocol mismatch")
            }
            let sizes = [manifest.imageSize, manifest.size].compactMap { $0 }
            guard !image.isEmpty, image.count <= limit, !sizes.isEmpty,
                  sizes.allSatisfy({ $0 == image.count }),
                  target != .rx || manifest.imageSize != nil else {
                throw MicFirmwareImageError.invalid("image size mismatch or bank overflow")
            }
            let digest = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
            let crc = Self.crc16(image)
            guard manifest.sha256.lowercased() == digest else {
                throw MicFirmwareImageError.invalid("SHA256 mismatch")
            }
            guard (manifest.crc16 == nil || manifest.crc16 == crc),
                  target != .rx || manifest.crc16 != nil else {
                throw MicFirmwareImageError.invalid("CRC16 mismatch or missing RX CRC16")
            }
            let revision = manifest.revision
            guard revision > 0 else { throw MicFirmwareImageError.invalid("revision must be nonzero") }
            let version = [24, 16, 8, 0].map { String((revision >> $0) & 255) }.joined(separator: ".")
            return MicFirmwareArtifact(metadata: .init(target: target, productID: manifest.productID,
                version: version, revision: revision, byteCount: image.count, sha256: digest, crc16: crc), contents: image)
        } catch let error as MicFirmwareImageError {
            throw error
        } catch {
            throw MicFirmwareImageError.invalid(error.localizedDescription)
        }
    }

    static func crc16(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return crc
    }

    private static func readRegularFile(_ url: URL, maximum: Int) throws -> Data {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw MicFirmwareImageError.invalid("absolute file URL required") }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maximum else {
            throw MicFirmwareImageError.invalid("not a regular file or exceeds size limit: \(url.lastPathComponent)")
        }
        let data = try Data(contentsOf: url)
        guard data.count == size else { throw MicFirmwareImageError.invalid("file changed while reading") }
        return data
    }

    private struct Manifest: Decodable {
        let protocolName: String
        let productID: String
        let imageSize: Int?
        let size: Int?
        let sha256: String
        let crc16: UInt16?
        let revision: UInt32

        enum CodingKeys: String, CodingKey {
            case protocolName = "protocol", productID = "product_id", imageSize = "image_size"
            case size, sha256, crc16 = "image_crc16", revision
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            protocolName = try c.decode(String.self, forKey: .protocolName)
            productID = try c.decode(String.self, forKey: .productID)
            imageSize = try c.decodeIfPresent(Int.self, forKey: .imageSize)
            size = try c.decodeIfPresent(Int.self, forKey: .size)
            sha256 = try c.decode(String.self, forKey: .sha256)
            crc16 = try c.decodeIfPresent(UInt16.self, forKey: .crc16)
            if let number = try? c.decode(UInt32.self, forKey: .revision) {
                revision = number
            } else {
                guard productID != "AC710RX" else { throw MicFirmwareImageError.invalid("RX revision must be an integer") }
                let text = try c.decode(String.self, forKey: .revision)
                if text.lowercased().hasPrefix("0x"), let number = UInt32(text.dropFirst(2), radix: 16) {
                    revision = number
                } else if let number = UInt32(text) {
                    revision = number
                } else {
                    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
                    let octets = parts.compactMap { UInt8($0) }
                    guard (1...4).contains(parts.count), octets.count == parts.count else {
                        throw MicFirmwareImageError.invalid("invalid revision")
                    }
                    revision = octets.enumerated().reduce(0) { $0 | UInt32($1.element) << (24 - $1.offset * 8) }
                }
            }
        }
    }
}
