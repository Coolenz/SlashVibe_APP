import CryptoKit
import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct ESP32P4FirmwareImagePolicy: Sendable, Equatable {
    public let maximumImageSize: Int
    public let allowedProjectNames: Set<String>

    public init(maximumImageSize: Int, allowedProjectNames: Set<String>) {
        precondition(maximumImageSize > 0, "maximumImageSize must be positive")
        precondition(!allowedProjectNames.isEmpty, "allowedProjectNames must not be empty")
        self.maximumImageSize = maximumImageSize
        self.allowedProjectNames = allowedProjectNames
    }
}

public struct ESP32P4FirmwareImageInspector: ScreenFirmwareImageInspector, Sendable {
    private static let imageMagic: UInt8 = 0xE9
    private static let chipIDOffset = 12
    private static let expectedChipID: UInt16 = 0x0012
    private static let appDescriptorOffset = 32
    private static let appDescriptorMagic: UInt32 = 0xABCD_5432
    private static let versionOffset = appDescriptorOffset + 16
    private static let projectNameOffset = versionOffset + 32
    private static let buildTimeOffset = projectNameOffset + 32
    private static let buildDateOffset = buildTimeOffset + 16
    private static let requiredHeaderLength = buildDateOffset + 16

    private let policy: ESP32P4FirmwareImagePolicy

    public init(policy: ESP32P4FirmwareImagePolicy) {
        self.policy = policy
    }

    public func inspectImage(at url: URL, manifestURL: URL?) throws -> ScreenFirmwareImageArtifact {
        let isRegularFile: Bool?
        do {
            isRegularFile = try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile
        } catch {
            throw ScreenFirmwareImagePreflightError.unreadable
        }
        guard isRegularFile == true else {
            throw ScreenFirmwareImagePreflightError.notRegularFile
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ScreenFirmwareImagePreflightError.unreadable
        }
        defer { try? handle.close() }

        var fileStatus = stat()
        guard Darwin.fstat(handle.fileDescriptor, &fileStatus) == 0 else {
            throw ScreenFirmwareImagePreflightError.unreadable
        }
        guard fileStatus.st_mode & S_IFMT == S_IFREG else {
            throw ScreenFirmwareImagePreflightError.notRegularFile
        }
        guard fileStatus.st_size > 0 else {
            throw ScreenFirmwareImagePreflightError.empty
        }
        guard fileStatus.st_size <= off_t(policy.maximumImageSize) else {
            throw ScreenFirmwareImagePreflightError.imageTooLarge(
                actual: Int(clamping: fileStatus.st_size),
                maximum: policy.maximumImageSize
            )
        }

        let image = try readBoundedImage(from: handle)
        guard image.count >= Self.requiredHeaderLength else {
            throw Self.invalidFormat("The image is too short to contain an ESP-IDF application descriptor.")
        }
        guard image[0] == Self.imageMagic else {
            throw Self.invalidFormat(
                String(format: "Expected ESP image magic 0x%02X at offset 0.", Self.imageMagic)
            )
        }
        let chipID = image.readLittleEndianUInt16(at: Self.chipIDOffset)
        guard chipID == Self.expectedChipID else {
            throw Self.invalidFormat(
                String(
                    format: "Unexpected ESP chip ID 0x%04X; expected ESP32-P4 0x%04X.",
                    chipID,
                    Self.expectedChipID
                )
            )
        }
        guard image.readLittleEndianUInt32(at: Self.appDescriptorOffset) == Self.appDescriptorMagic else {
            throw Self.invalidFormat("The ESP-IDF application descriptor magic is missing at offset 32.")
        }

        let version = try Self.descriptorString(
            in: image,
            offset: Self.versionOffset,
            length: 32,
            fieldName: "version"
        )
        guard ScreenFirmwareSemanticVersion(version) != nil else {
            throw Self.invalidFormat(
                "The ESP-IDF version '\(version)' must use numeric major.minor.patch format."
            )
        }
        let projectName = try Self.descriptorString(
            in: image,
            offset: Self.projectNameOffset,
            length: 32,
            fieldName: "project name"
        )
        guard policy.allowedProjectNames.contains(projectName) else {
            let expected = policy.allowedProjectNames.sorted().joined(separator: ", ")
            throw Self.invalidFormat(
                "Unexpected ESP-IDF project '\(projectName)'; expected one of: \(expected)."
            )
        }
        let buildTime = try Self.descriptorString(
            in: image,
            offset: Self.buildTimeOffset,
            length: 16,
            fieldName: "build time",
            allowEmpty: true
        )
        let buildDate = try Self.descriptorString(
            in: image,
            offset: Self.buildDateOffset,
            length: 16,
            fieldName: "build date",
            allowEmpty: true
        )

        let digestHex = SHA256.hash(data: image)
            .map { String(format: "%02x", $0) }
            .joined()
        let layoutSHA256 = try Self.readLayoutSHA256(imageURL: url, manifestURL: manifestURL, imageSHA256: digestHex)
        let build = [buildDate, buildTime].filter { !$0.isEmpty }.joined(separator: " ")

        return ScreenFirmwareImageArtifact(
            metadata: ScreenFirmwareImageMetadata(
                url: url,
                displayName: url.lastPathComponent,
                projectName: projectName,
                version: version,
                buildDate: build,
                byteCount: image.count,
                sha256: digestHex,
                elfSHA256: image.count >= 208
                    ? image[176..<208].map { String(format: "%02x", $0) }.joined()
                    : nil,
                layoutSHA256: layoutSHA256
            ),
            contents: image
        )
    }

    private static func readLayoutSHA256(imageURL: URL, manifestURL: URL?, imageSHA256: String) throws -> String? {
        let url = manifestURL ?? imageURL.appendingPathExtension("manifest.json")
        let maximumSize = 64 * 1024
        do {
            let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard attributes.isRegularFile == true,
                  let size = attributes.fileSize, (1...maximumSize).contains(size) else {
                throw ScreenFirmwareLayoutError.invalidManifest
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: maximumSize + 1), data.count == size else {
                throw ScreenFirmwareLayoutError.invalidManifest
            }
            let manifest = try JSONDecoder().decode(ScreenFirmwareLayoutManifest.self, from: data)
            let layoutSHA256 = manifest.layoutSHA256.lowercased()
            guard manifest.imageSHA256.lowercased() == imageSHA256.lowercased(),
                  ScreenDebugLineParser.validDigest(layoutSHA256) != nil else {
                throw ScreenFirmwareLayoutError.invalidManifest
            }
            return layoutSHA256
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            if manifestURL == nil { return nil }
            throw ScreenFirmwareLayoutError.missingManifest
        } catch {
            throw ScreenFirmwareLayoutError.invalidManifest
        }
    }

    private static func descriptorString(
        in data: Data,
        offset: Int,
        length: Int,
        fieldName: String,
        allowEmpty: Bool = false
    ) throws -> String {
        let field = data[offset..<(offset + length)]
        let content = field.prefix { $0 != 0 }
        guard let decoded = String(bytes: content, encoding: .utf8) else {
            throw invalidFormat("The ESP-IDF \(fieldName) is not valid UTF-8.")
        }
        let value = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmpty || !value.isEmpty else {
            throw invalidFormat("The ESP-IDF \(fieldName) is empty.")
        }
        return value
    }

    private static func invalidFormat(_ reason: String) -> ScreenFirmwareImagePreflightError {
        .invalidFormat(reason)
    }

    private func readBoundedImage(from handle: FileHandle) throws -> Data {
        var image = Data()
        image.reserveCapacity(min(Int(clamping: policy.maximumImageSize), 64 * 1024))

        do {
            while image.count <= policy.maximumImageSize {
                let remaining = policy.maximumImageSize - image.count + 1
                let readCount = min(remaining, 64 * 1024)
                guard let chunk = try handle.read(upToCount: readCount), !chunk.isEmpty else {
                    break
                }
                image.append(chunk)
            }
        } catch {
            throw ScreenFirmwareImagePreflightError.unreadable
        }

        guard image.count <= policy.maximumImageSize else {
            throw ScreenFirmwareImagePreflightError.imageTooLarge(
                actual: image.count,
                maximum: policy.maximumImageSize
            )
        }
        return image
    }
}

private extension Data {
    func readLittleEndianUInt16(at offset: Int) -> UInt16 {
        UInt16(self[offset])
            | (UInt16(self[offset + 1]) << 8)
    }

    func readLittleEndianUInt32(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
