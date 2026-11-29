import Foundation

/// Plugin manifest scan port: a single full read, no periodic scanning and no directory watching. The Infrastructure adapter implements it
/// and translates errors at the boundary; a missing top-level directory is a normal empty state (no plugins installed), returning an empty manifest list without throwing.
public protocol DevicePluginManifestSource: Sendable {
    func manifests() async -> [DevicePluginScanOutcome]
}
