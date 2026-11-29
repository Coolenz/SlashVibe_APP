import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Reads a version-pinned package shipped as part of the signed application.
/// No network lookup, download cache, or fallback to an external firmware directory.
/// The in-repo bundle is an empty manifest (`targets: {}`): the default build ships no firmware, availableTargets is empty,
/// device updates only go through post-sign-in remote distribution; images exist only when a complete bundle is injected at build time.
public struct BundledDeviceFirmwareCatalog: Sendable {
    private struct File: Decodable {
        let path: String
        let sha256: String
    }
    private struct Entry: Decodable {
        let image: File
        let manifest: File?
        let assets: File?
    }
    private struct Catalog: Decodable {
        let version: Int
        let targets: [String: Entry]
    }

    private let resourcesURL: URL?

    /// The same upper byte limit of Screen display assets as `ScreenUIAssetImageInspector.maximumImageSize` (SlashVibeDeviceClient):
    /// the inspector rechecks uploaded assets, and drift on either side makes the inspection fail explicitly.
    private static let maximumScreenUIAssetImageSize = 0x380000

    public init(resourcesURL: URL?) { self.resourcesURL = resourcesURL }

    public func files(for target: DeviceFirmwareTarget) throws -> (imageURL: URL, manifestURL: URL?, assetsURL: URL?) {
        do {
            let (root, catalog) = try loadCatalog()
            guard let entry = catalog.targets[target.rawValue] else {
                throw invalid("no firmware is declared for \(target.rawValue)")
            }
            guard target == .p4 ? entry.manifest == nil : (entry.manifest != nil && entry.assets == nil) else {
                throw invalid("invalid target package")
            }
            return (
                try validate(entry.image, root: root, maximum: 5 * 1024 * 1024),
                try entry.manifest.map { try validate($0, root: root, maximum: 64 * 1024) },
                try entry.assets.map { try validate($0, root: root, maximum: Self.maximumScreenUIAssetImageSize) }
            )
        } catch let error as DeviceFirmwareUpdateError { throw error }
        catch { throw invalid(error.localizedDescription) }
    }

    /// Only declared targets participate; absence is not a corrupt package.
    public func availableTargets() throws -> [DeviceFirmwareTarget] {
        do {
            let (_, catalog) = try loadCatalog()
            return [.tx, .rx, .p4].filter { catalog.targets[$0.rawValue] != nil }
        } catch let error as DeviceFirmwareUpdateError { throw error }
        catch { throw invalid(error.localizedDescription) }
    }

    private func loadCatalog() throws -> (URL, Catalog) {
        guard let resourcesURL else { throw invalid("DeviceFirmware.bundle is missing from the application") }
        let root = resourcesURL.resolvingSymlinksInPath().standardizedFileURL
        let data = try read(root.appendingPathComponent("catalog.json"), maximum: 64 * 1024)
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        guard catalog.version == 1, Set(catalog.targets.keys).isSubset(of: ["p4", "tx", "rx"]) else {
            throw invalid("catalog version or target is invalid")
        }
        return (root, catalog)
    }

    private func validate(_ file: File, root: URL, maximum: Int) throws -> URL {
        let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw invalid("invalid relative resource path")
        }
        let url = root.appendingPathComponent(file.path).resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(root.path + "/") else { throw invalid("resource is outside the firmware package") }
        let data = try read(url, maximum: maximum)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == file.sha256 else { throw invalid("SHA256 mismatch: \(file.path)") }
        return url
    }

    private func read(_ url: URL, maximum: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, (1...maximum).contains(size) else {
            throw invalid("missing, non-regular, or oversized resource: \(url.lastPathComponent)")
        }
        let data = try Data(contentsOf: url)
        guard data.count == size else { throw invalid("resource changed while reading") }
        return data
    }

    private func invalid(_ detail: String) -> DeviceFirmwareUpdateError {
        .invalidRequest("Bundled firmware is unavailable or invalid: \(detail)")
    }
}
