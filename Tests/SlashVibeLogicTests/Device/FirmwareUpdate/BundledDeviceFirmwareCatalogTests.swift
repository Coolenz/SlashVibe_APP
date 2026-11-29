import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure

@Suite
struct BundledDeviceFirmwareCatalogTests {
    @Test
    func routesAllTargetsAndIncludesP4Resources() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let catalog = BundledDeviceFirmwareCatalog(resourcesURL: fixture.root)
        for target in [DeviceFirmwareTarget.p4, .tx, .rx] {
            let files = try catalog.files(for: target)
            #expect(files.imageURL == fixture.root.appendingPathComponent(target.rawValue + ".bin").resolvingSymlinksInPath())
            #expect((files.manifestURL != nil) == (target != .p4))
            #expect((files.assetsURL != nil) == (target == .p4))
        }
    }

    @Test
    func missingPackageAndModifiedPayloadFailExplicitly() throws {
        #expect(throws: DeviceFirmwareUpdateError.self) {
            try BundledDeviceFirmwareCatalog(resourcesURL: nil).files(for: .tx)
        }
        let fixture = try Fixture()
        defer { fixture.remove() }
        let catalog = BundledDeviceFirmwareCatalog(resourcesURL: fixture.root)
        try Data("modified".utf8).write(to: fixture.root.appendingPathComponent("tx.bin"))
        #expect(throws: DeviceFirmwareUpdateError.self) { try catalog.files(for: .tx) }
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("rx.json"))
        #expect(throws: DeviceFirmwareUpdateError.self) { try catalog.files(for: .rx) }

        // Path escapes and unknown target names are rejected outright; a missing entry errors only when that target is requested.
        try Data("tx.bin".utf8).write(to: fixture.root.appendingPathComponent("tx.bin"))
        var targets = fixture.targets
        targets["tx"]?["image"]?["path"] = "../tx.bin"
        try fixture.write(targets)
        #expect(throws: DeviceFirmwareUpdateError.self) { try catalog.files(for: .tx) }
        targets = fixture.targets
        targets["rx"] = nil
        try fixture.write(targets)
        #expect(try catalog.availableTargets() == [.tx, .p4])
        #expect(throws: DeviceFirmwareUpdateError.self) { try catalog.files(for: .rx) }
        targets["other"] = fixture.targets["rx"]
        try fixture.write(targets)
        #expect(throws: DeviceFirmwareUpdateError.self) { try catalog.availableTargets() }
    }
}

struct Fixture {
    let root: URL
    let targets: [String: [String: [String: String]]]
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("firmware-catalog-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var targets: [String: [String: [String: String]]] = [:]
        for target in ["p4", "tx", "rx"] {
            var entry: [String: [String: String]] = [:]
            let files = target == "p4" ? ["image": "p4.bin", "assets": "ui.bin"] : ["image": target + ".bin", "manifest": target + ".json"]
            for (kind, name) in files {
                let bytes = Data(name.utf8)
                try bytes.write(to: root.appendingPathComponent(name))
                entry[kind] = ["path": name, "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()]
            }
            targets[target] = entry
        }
        self.targets = targets
        try write(targets)
    }
    func write(_ targets: [String: [String: [String: String]]]) throws {
        try JSONSerialization.data(withJSONObject: ["version": 1, "targets": targets]).write(to: root.appendingPathComponent("catalog.json"))
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
