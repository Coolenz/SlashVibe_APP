import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing

@Suite
struct MergedDeviceFirmwareCatalogTests {
    /// Built-in catalog fixture: a single rx entry (image + manifest sidecar; the catalog re-verifies the sha itself).
    private func makeBundledFixture() throws -> (root: URL, bundled: BundledDeviceFirmwareCatalog) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-bundled-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let image = Data("bundled-rx-image".utf8)
        let manifest = Data(#"{"protocol":"sv-rx-uart-ota-v1","product_id":"AC710RX"}"#.utf8)
        try image.write(to: root.appendingPathComponent("rx.bin"))
        try manifest.write(to: root.appendingPathComponent("rx.json"))
        func sha(_ data: Data) -> String {
            CryptoKit.SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let catalogJSON = """
        {"version":1,"targets":{"rx":{"image":{"path":"rx.bin","sha256":"\(sha(image))"},
        "manifest":{"path":"rx.json","sha256":"\(sha(manifest))"}}}}
        """
        try Data(catalogJSON.utf8).write(to: root.appendingPathComponent("catalog.json"))
        return (root, BundledDeviceFirmwareCatalog(resourcesURL: root))
    }

    @Test
    func fallsBackToBundledWithoutRemote() throws {
        let (_, bundled) = try makeBundledFixture()
        let merged = MergedDeviceFirmwareCatalog(bundled: bundled)
        #expect(try merged.availableTargets() == [.rx])
        let files = try merged.files(for: .rx)
        #expect(files.imageURL.lastPathComponent == "rx.bin")
        #expect(files.manifestURL?.lastPathComponent == "rx.json")
    }

    /// A non-empty remote slot = the manifest has ruled: the remote exclusively owns the target set, and built-in entries are not mixed in.
    @Test
    func remoteSlotGovernsTargetsAndFiles() throws {
        let (_, bundled) = try makeBundledFixture()
        let merged = MergedDeviceFirmwareCatalog(bundled: bundled)
        let stagedTX = StagedDeviceFirmwareFiles(
            imageURL: URL(fileURLWithPath: "/tmp/remote/tx.bin"),
            manifestURL: URL(fileURLWithPath: "/tmp/remote/tx.json"),
            assetsURL: nil, totalBytes: 500)
        merged.installRemote([.tx: stagedTX])
        #expect(try merged.availableTargets() == [.tx])
        #expect(try merged.files(for: .tx).imageURL == stagedTX.imageURL)
        merged.clearRemote()
        #expect(try merged.availableTargets() == [.rx])
    }
}
