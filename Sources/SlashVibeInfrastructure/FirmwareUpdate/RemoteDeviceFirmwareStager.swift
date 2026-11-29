import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Remote firmware stager: downloads target by target per plan into the Updates/ staging area, and prepares the file shape of the existing install path.
/// TX/RX is distributed as a single .bin; the sidecar manifest required by the install inspector (TXRXFirmwareImageInspector)
/// is synthesized locally: revision comes from the four-segment version in the manifest (isomorphic to the device protocol's packed form), sha256/size come from
/// the measured on-disk file, and CRC16 is computed on the client — the inspector rechecks all fields, and a synthesized value that does not match the file fails.
/// product_id/protocol follow the current AC710 generation constants: when the remote distributes firmware of another generation, the
/// server manifest must first be extended to declare the product generation, otherwise the inspector explicitly rejects it as a mismatch (no blind flashing).
public struct RemoteDeviceFirmwareStager: RemoteDeviceFirmwareStagingPort {
    private let downloader: UpdatePackageDownloader

    public init(downloader: UpdatePackageDownloader = UpdatePackageDownloader()) {
        self.downloader = downloader
    }

    public func stage(
        targets: DeviceUpdatePlannedTargets,
        manifestSource: any UpdateManifestSource,
        appVersion: String,
        channel: UpdateChannel,
        progress: (@Sendable (Int64) -> Void)?
    ) async throws -> [DeviceFirmwareTarget: StagedDeviceFirmwareFiles] {
        var staged: [DeviceFirmwareTarget: StagedDeviceFirmwareFiles] = [:]
        // Cumulative progress across packages: the full byte count of earlier packages is the offset base for later packages' callbacks.
        var completedBytes: Int64 = 0

        if let release = targets.p4 {
            // Cumulative progress across packages: the full byte count of earlier packages is the immutable offset base for subsequent packages' callbacks.
            let p4Base = completedBytes
            let imageURL = try await downloader.download(
                release.package, manifestSource: manifestSource,
                appVersion: appVersion, channel: channel,
                progress: { byte in progress?(p4Base + byte) })
            var assetsURL: URL?
            var totalBytes = release.package.sizeBytes
            if let assets = release.assets {
                let assetsBase = p4Base + release.package.sizeBytes
                assetsURL = try await downloader.download(
                    assets, manifestSource: manifestSource,
                    appVersion: appVersion, channel: channel,
                    progress: { byte in progress?(assetsBase + byte) })
                totalBytes += assets.sizeBytes
            }
            completedBytes += totalBytes
            progress?(completedBytes)
            staged[.p4] = StagedDeviceFirmwareFiles(
                imageURL: imageURL, manifestURL: nil, assetsURL: assetsURL, totalBytes: totalBytes)
        }
        if let release = targets.tx {
            let files = try await stageMic(target: .tx, package: release.package,
                versionText: release.version.text,
                manifestSource: manifestSource, appVersion: appVersion, channel: channel,
                baseOffset: completedBytes, progress: progress)
            completedBytes += files.totalBytes
            staged[.tx] = files
        }
        if let release = targets.rx {
            let files = try await stageMic(target: .rx, package: release.package,
                versionText: release.version.text,
                manifestSource: manifestSource, appVersion: appVersion, channel: channel,
                baseOffset: completedBytes, progress: progress)
            completedBytes += files.totalBytes
            staged[.rx] = files
        }
        return staged
    }

    private func stageMic(
        target: DeviceFirmwareTarget,
        package: UpdatePackageReference,
        versionText: String,
        manifestSource: any UpdateManifestSource,
        appVersion: String,
        channel: UpdateChannel,
        baseOffset: Int64,
        progress: (@Sendable (Int64) -> Void)?
    ) async throws -> StagedDeviceFirmwareFiles {
        let imageURL = try await downloader.download(
            package, manifestSource: manifestSource, appVersion: appVersion, channel: channel,
            progress: { byte in progress?(baseOffset + byte) })
        let manifestURL = try synthesizeMicManifest(
            target: target, versionText: versionText,
            packageSHA256: package.sha256, imageURL: imageURL)
        return StagedDeviceFirmwareFiles(
            imageURL: imageURL, manifestURL: manifestURL, assetsURL: nil,
            totalBytes: package.sizeBytes)
    }

    /// Write the sidecar manifest to disk (in the same directory as the image, named by the package SHA256, and cleaned up together with removeStagedPackage).
    private func synthesizeMicManifest(
        target: DeviceFirmwareTarget,
        versionText: String,
        packageSHA256: String,
        imageURL: URL
    ) throws -> URL {
        let (productID, protocolName, packedRevision): (String, String, UInt32)
        switch target {
        case .tx:
            guard let version = TXFirmwareVersion(string: versionText) else {
                throw UpdatePackageDownloadError.unexpectedResponse("unparseable TX version \(versionText)")
            }
            (productID, protocolName, packedRevision) = ("AC710TX", "sv-tx-usb-ota-v1", version.packed)
        case .rx:
            guard let version = RXFirmwareVersion(string: versionText) else {
                throw UpdatePackageDownloadError.unexpectedResponse("unparseable RX version \(versionText)")
            }
            (productID, protocolName, packedRevision) = ("AC710RX", "sv-rx-uart-ota-v1", version.packed)
        case .p4:
            throw UpdatePackageDownloadError.unexpectedResponse("P4 has no mic manifest")
        }

        let imageData = try Data(contentsOf: imageURL)
        let digest = SHA256.hash(data: imageData).map { String(format: "%02x", $0) }.joined()
        guard digest == packageSHA256.lowercased() else {
            // The downloader already verified once; a mismatch here means the staged file was modified concurrently, and entering install is forbidden.
            throw UpdatePackageDownloadError.checksumMismatch(
                expected: packageSHA256, actual: digest, url: imageURL)
        }
        let manifestURL = imageURL.deletingLastPathComponent()
            .appendingPathComponent("\(packageSHA256).txrx-manifest.json", isDirectory: false)
        let manifest: [String: Any] = [
            "protocol": protocolName,
            "product_id": productID,
            "image_size": imageData.count,
            "size": imageData.count,
            "sha256": digest,
            "image_crc16": Self.crc16(imageData),
            "revision": packedRevision,
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            throw UpdatePackageDownloadError.unexpectedResponse("sidecar manifest write failed: \(error.localizedDescription)")
        }
        return manifestURL
    }

    /// The same CRC-16/XMODEM polynomial as `TXRXFirmwareImageInspector.crc16` (SlashVibeDeviceClient):
    /// the manifest's `image_crc16` is rechecked by the install-side inspector, and drift between the two algorithms
    /// fails explicitly at install time.
    private static func crc16(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return crc
    }
}
