import Foundation

/// A single target's staged firmware file (its form after a remote-distribution download lands on disk).
/// totalBytes is the unified progress weight: P4 = image bytes, TX/RX = package bytes.
public struct StagedDeviceFirmwareFiles: Sendable, Equatable {
    public let imageURL: URL
    /// Manifest beside the image: the synthesized TX/RX sidecar, or the P4 layout manifest written by the stager.
    public let manifestURL: URL?
    public let totalBytes: Int64

    public init(imageURL: URL, manifestURL: URL?, totalBytes: Int64) {
        self.imageURL = imageURL
        self.manifestURL = manifestURL
        self.totalBytes = totalBytes
    }
}

/// Remote firmware staging port: downloads the packages of in-plan targets into the update staging area and prepares
/// the file form required by the existing install path (TX/RX get a synthesized sidecar manifest); implemented by Infrastructure.
public protocol RemoteDeviceFirmwareStagingPort: Sendable {
    /// progress reports the **cumulative across packages** downloaded bytes.
    func stage(targets: DeviceUpdatePlannedTargets,
               manifestSource: any UpdateManifestSource,
               appVersion: String,
               channel: UpdateChannel,
               progress: (@Sendable (Int64) -> Void)?) async throws
        -> [DeviceFirmwareTarget: StagedDeviceFirmwareFiles]
}
