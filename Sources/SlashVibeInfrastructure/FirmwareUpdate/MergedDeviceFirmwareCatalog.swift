import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Merged catalog source of the built-in catalog + remote staging: the availableTargets / bundledFirmware closure seams of DeviceFirmwareWorkflowCoordinator
/// are synchronous, so a lock protects the remote slot.
/// Remote slot non-empty = the remote manifest has been adjudicated and staged, and the remote then has exclusive use (targets outside the plan do not run the built-in package,
/// to avoid breaking the dependency pairing between the built-in old TX/RX and the remote combination); when the slot is empty it falls back to the built-in catalog
/// (the default build's built-in catalog is an empty manifest, in which case there are no available targets, which is not a fault).
public final class MergedDeviceFirmwareCatalog: @unchecked Sendable {
    private let lock = NSLock()
    private let bundled: BundledDeviceFirmwareCatalog
    private var remoteFiles: [DeviceFirmwareTarget: StagedDeviceFirmwareFiles] = [:]

    public init(bundled: BundledDeviceFirmwareCatalog) {
        self.bundled = bundled
    }

    public func installRemote(_ files: [DeviceFirmwareTarget: StagedDeviceFirmwareFiles]) {
        lock.lock()
        remoteFiles = files
        lock.unlock()
    }

    public func clearRemote() {
        lock.lock()
        remoteFiles = [:]
        lock.unlock()
    }

    public func availableTargets() throws -> [DeviceFirmwareTarget] {
        lock.lock()
        let remote = remoteFiles
        lock.unlock()
        if !remote.isEmpty {
            return [.tx, .rx, .p4].filter { remote[$0] != nil }
        }
        return try bundled.availableTargets()
    }

    public func files(for target: DeviceFirmwareTarget) throws
        -> (imageURL: URL, manifestURL: URL?, assetsURL: URL?) {
        lock.lock()
        let staged = remoteFiles[target]
        lock.unlock()
        if let staged {
            return (staged.imageURL, staged.manifestURL, staged.assetsURL)
        }
        return try bundled.files(for: target)
    }
}
