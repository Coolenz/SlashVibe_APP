import Foundation

/// A single target's staged firmware file (its form after a remote-distribution download lands on disk).
/// totalBytes is the unified progress weight: P4 = image + assets bytes, TX/RX = package bytes.
public struct StagedDeviceFirmwareFiles: Sendable, Equatable {
    public let imageURL: URL
    /// Sidecar manifest for TX/RX (remote single .bin distribution, synthesized by the client); nil for P4.
    public let manifestURL: URL?
    public let assetsURL: URL?
    public let totalBytes: Int64

    public init(imageURL: URL, manifestURL: URL?, assetsURL: URL?, totalBytes: Int64) {
        self.imageURL = imageURL
        self.manifestURL = manifestURL
        self.assetsURL = assetsURL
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
