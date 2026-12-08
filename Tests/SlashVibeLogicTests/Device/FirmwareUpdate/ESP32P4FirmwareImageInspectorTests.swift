import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceClient

@Suite
struct ESP32P4FirmwareImageInspectorTests {
    @Test
    func readsDescriptorAndComputesWholeImageDigest() throws {
        let image = makeESP32P4Image(
            version: "2.4.1",
            projectName: "lvgl_demo_v9",
            buildTime: " 17:22:04 ",
            buildDate: " Jul 23 2026 "
        )
        let url = try writeTemporaryImage(image, filename: "slashvibe-screen-2.4.1.bin")
        defer { removeTemporaryItem(url) }

        let artifact = try makeInspector().inspectImage(at: url)
        let metadata = artifact.metadata
        let expectedSHA = SHA256.hash(data: image)
            .map { String(format: "%02x", $0) }
            .joined()

        #expect(metadata.url == url)
        #expect(metadata.displayName == "slashvibe-screen-2.4.1.bin")
        #expect(metadata.projectName == "lvgl_demo_v9")
        #expect(metadata.version == "2.4.1")
        #expect(metadata.buildDate == "Jul 23 2026 17:22:04")
        #expect(metadata.byteCount == image.count)
        #expect(metadata.sha256 == expectedSHA)
        #expect(artifact.contents == image)
    }

    @Test
    func sizeGuardAcceptsExactSizeAndRejectsOversizeBeforeReading() throws {
        let image = makeESP32P4Image()
        let url = try writeTemporaryImage(image)
        defer { removeTemporaryItem(url) }

        let exact = ESP32P4FirmwareImageInspector(policy: .init(
            maximumImageSize: image.count,
            allowedProjectNames: ["lvgl_demo_v9"]
        ))
        #expect(try exact.inspectImage(at: url).metadata.byteCount == image.count)

        let tooSmall = ESP32P4FirmwareImageInspector(policy: .init(
            maximumImageSize: image.count - 1,
            allowedProjectNames: ["lvgl_demo_v9"]
        ))
        #expect(throws: ScreenFirmwareImagePreflightError.imageTooLarge(
            actual: image.count,
            maximum: image.count - 1
        )) {
            try tooSmall.inspectImage(at: url)
        }

        // A large sparse file is rejected by descriptor size first, without reading the content.
        let sparseURL = try writeTemporaryImage(makeESP32P4Image())
        defer { removeTemporaryItem(sparseURL) }
        let handle = try FileHandle(forWritingTo: sparseURL)
        try handle.truncate(atOffset: 512 * 1024 * 1024)
        try handle.close()

        #expect(throws: ScreenFirmwareImagePreflightError.imageTooLarge(
            actual: 512 * 1024 * 1024,
            maximum: 4096
        )) {
            try makeInspector().inspectImage(at: sparseURL)
        }
    }

    @Test
    func rejectsUnreadableNonRegularEmptyAndTruncatedInputs() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).bin")
        #expect(throws: ScreenFirmwareImagePreflightError.unreadable) {
            try makeInspector().inspectImage(at: missing)
        }

        let directory = makeTemporaryDirectory()
        defer { removeTemporaryItem(directory) }
        #expect(throws: ScreenFirmwareImagePreflightError.notRegularFile) {
            try makeInspector().inspectImage(at: directory)
        }

        let empty = try writeTemporaryImage(Data())
        defer { removeTemporaryItem(empty) }
        #expect(throws: ScreenFirmwareImagePreflightError.empty) {
            try makeInspector().inspectImage(at: empty)
        }

        let truncated = try writeTemporaryImage(Data([0xE9, 0, 0, 0]))
        defer { removeTemporaryItem(truncated) }
        #expect(throws: ScreenFirmwareImagePreflightError.invalidFormat(
            "The image is too short to contain an ESP-IDF application descriptor."
        )) {
            try makeInspector().inspectImage(at: truncated)
        }
    }

    /// Every required field in the descriptor is validated: image/descriptor magic, chip model, three-part numeric version, project name UTF-8.
    @Test
    func rejectsMalformedDescriptorFields() throws {
        var badImageMagic = makeESP32P4Image()
        badImageMagic[0] = 0
        let badImageURL = try writeTemporaryImage(badImageMagic)
        defer { removeTemporaryItem(badImageURL) }
        #expect(throws: ScreenFirmwareImagePreflightError.invalidFormat(
            "Expected ESP image magic 0xE9 at offset 0."
        )) {
            try makeInspector().inspectImage(at: badImageURL)
        }

        var badDescriptorMagic = makeESP32P4Image()
        badDescriptorMagic[32] = 0
        let badDescriptorURL = try writeTemporaryImage(badDescriptorMagic)
        defer { removeTemporaryItem(badDescriptorURL) }
        #expect(throws: ScreenFirmwareImagePreflightError.invalidFormat(
            "The ESP-IDF application descriptor magic is missing at offset 32."
        )) {
            try makeInspector().inspectImage(at: badDescriptorURL)
        }

        for chipID in [UInt16(0x0009), UInt16(0x1200)] {
            let url = try writeTemporaryImage(makeESP32P4Image(chipID: chipID))
            defer { removeTemporaryItem(url) }
            #expect(throws: ScreenFirmwareImagePreflightError.invalidFormat(
                String(format: "Unexpected ESP chip ID 0x%04X; expected ESP32-P4 0x0012.", chipID)
            )) {
                try makeInspector().inspectImage(at: url)
            }
        }

        for version in [
            "v2.4.1",
            "b08f1e1-dirty",
            "2.4.1-beta",
            "2.4.1+build",
            "2.4",
            "2.4.1.0",
            "18446744073709551616.0.0",
        ] {
            let url = try writeTemporaryImage(makeESP32P4Image(version: version))
            defer { removeTemporaryItem(url) }
            #expect(throws: ScreenFirmwareImagePreflightError.invalidFormat(
                "The ESP-IDF version '\(version)' must use numeric major.minor.patch format."
            )) {
                try makeInspector().inspectImage(at: url)
            }
        }

        let emptyVersionURL = try writeTemporaryImage(makeESP32P4Image(version: ""))
        defer { removeTemporaryItem(emptyVersionURL) }
        #expect(throws: ScreenFirmwareImagePreflightError.invalidFormat(
            "The ESP-IDF version is empty."
        )) {
            try makeInspector().inspectImage(at: emptyVersionURL)
        }

        var invalidProject = makeESP32P4Image()
        invalidProject[80] = 0xFF
        let invalidProjectURL = try writeTemporaryImage(invalidProject)
        defer { removeTemporaryItem(invalidProjectURL) }
        #expect(throws: ScreenFirmwareImagePreflightError.invalidFormat(
            "The ESP-IDF project name is not valid UTF-8."
        )) {
            try makeInspector().inspectImage(at: invalidProjectURL)
        }
    }

    @Test
    func enforcesInjectedProjectAllowlist() throws {
        let url = try writeTemporaryImage(makeESP32P4Image(projectName: "other_product"))
        defer { removeTemporaryItem(url) }

        #expect(throws: ScreenFirmwareImagePreflightError.invalidFormat(
            "Unexpected ESP-IDF project 'other_product'; expected one of: lvgl_demo_v9."
        )) {
            try makeInspector().inspectImage(at: url)
        }

        let alternatePolicy = ESP32P4FirmwareImageInspector(policy: .init(
            maximumImageSize: 4096,
            allowedProjectNames: ["other_product"]
        ))
        #expect(try alternatePolicy.inspectImage(at: url).metadata.projectName == "other_product")
    }

    @Test
    func selectedArtifactKeepsTheInspectedBytesWhenPathChanges() throws {
        let original = makeESP32P4Image(version: "1.0.0")
        let replacement = makeESP32P4Image(version: "1.0.1")
        let url = try writeTemporaryImage(original)
        defer { removeTemporaryItem(url) }
        let selected = try makeInspector().inspectImage(at: url)

        try replacement.write(to: url, options: .atomic)

        #expect(selected.contents == original)
        #expect(selected.metadata.version == "1.0.0")
        #expect(selected.metadata.sha256 == SHA256.hash(data: selected.contents)
            .map { String(format: "%02x", $0) }
            .joined())
        #expect(try makeInspector().inspectImage(at: url).contents == replacement)
    }

    /// The release manifest may carry digests in uppercase; the inspector compares them case-insensitively and normalizes layoutSHA256 to lowercase.
    @Test
    func acceptsUppercaseManifestDigests() throws {
        let image = makeESP32P4Image()
        let url = try writeTemporaryImage(image)
        defer { removeTemporaryItem(url) }
        let digest = SHA256.hash(data: image)
            .map { String(format: "%02X", $0) }
            .joined()
        let manifestURL = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).manifest.json")
        let manifest: [String: String] = [
            "sha256": digest,
            "layout_sha256": ScreenFirmwareLayout.sha256.uppercased(),
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)

        let artifact = try makeInspector().inspectImage(at: url, manifestURL: manifestURL)
        #expect(artifact.metadata.layoutSHA256 == ScreenFirmwareLayout.sha256)
    }
}

private func makeInspector() -> ESP32P4FirmwareImageInspector {
    ESP32P4FirmwareImageInspector(policy: .init(
        maximumImageSize: 4096,
        allowedProjectNames: ["lvgl_demo_v9"]
    ))
}

private func makeESP32P4Image(
    chipID: UInt16 = 0x0012,
    version: String = "1.0.0",
    projectName: String = "lvgl_demo_v9",
    buildTime: String = "12:00:00",
    buildDate: String = "Jul 23 2026"
) -> Data {
    var image = Data(repeating: 0, count: 192)
    image[0] = 0xE9
    image[12] = UInt8(truncatingIfNeeded: chipID)
    image[13] = UInt8(truncatingIfNeeded: chipID >> 8)
    image.replaceSubrange(32..<36, with: [0x32, 0x54, 0xCD, 0xAB])
    writeDescriptorString(version, into: &image, offset: 48, length: 32)
    writeDescriptorString(projectName, into: &image, offset: 80, length: 32)
    writeDescriptorString(buildTime, into: &image, offset: 112, length: 16)
    writeDescriptorString(buildDate, into: &image, offset: 128, length: 16)
    image.replaceSubrange(160..<192, with: Data((0..<32).map(UInt8.init)))
    return image
}

private func writeDescriptorString(
    _ value: String,
    into data: inout Data,
    offset: Int,
    length: Int
) {
    let bytes = Array(value.utf8.prefix(length - 1))
    data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
}

private func writeTemporaryImage(
    _ data: Data,
    filename: String = "screen-\(UUID().uuidString).bin"
) throws -> URL {
    let directory = makeTemporaryDirectory()
    let url = directory.appendingPathComponent(filename)
    try data.write(to: url, options: .atomic)
    return url
}

private func makeTemporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("SlashVibeFirmwareImageTests-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func removeTemporaryItem(_ url: URL) {
    let target = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
    try? FileManager.default.removeItem(at: target)
}
