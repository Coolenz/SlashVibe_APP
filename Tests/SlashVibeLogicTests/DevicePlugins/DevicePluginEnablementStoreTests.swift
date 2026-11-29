import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

// Persistence contract of the enablement state file: docs/modules/EmbeddedSystemIntegration/plugin-package-v1.md
// "Enablement state".
@Suite
struct DevicePluginEnablementStoreTests {
    private func makeStore() -> (store: DevicePluginEnablementStore, fileURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-plugin-enablement-store-\(UUID().uuidString)", isDirectory: true)
        let fileURL = directory.appendingPathComponent("plugin-state.json", isDirectory: false)
        return (DevicePluginEnablementStore(fileURL: fileURL), fileURL)
    }

    @Test
    func missingFileMeansEverythingEnabled() async throws {
        let (store, fileURL) = makeStore()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        #expect(try await store.loadDisabledPluginIDs().isEmpty)
    }

    @Test
    func saveRewritesTheWholeDisabledListInPinnedShape() async throws {
        let (store, fileURL) = makeStore()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        try await store.saveDisabledPluginIDs(["b.beta", "a.alpha"])
        // The file shape is a cross-version persistence contract: a JSON object, only one disabled array, sorted by id.
        #expect(
            String(decoding: try Data(contentsOf: fileURL), as: UTF8.self)
                == #"{"disabled":["a.alpha","b.beta"]}"#)
        #expect(try await store.loadDisabledPluginIDs() == ["a.alpha", "b.beta"])

        // Whole-file rewrite: after one id is removed, it no longer appears in the file.
        try await store.saveDisabledPluginIDs(["a.alpha"])
        #expect(try await store.loadDisabledPluginIDs() == ["a.alpha"])
    }

    @Test
    func unreadableFileThrowsAndIsLeftUntouched() async throws {
        let (store, fileURL) = makeStore()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = Data(#"{"disabled": "a.alpha"}"#.utf8)
        try corrupt.write(to: fileURL)

        await #expect(throws: DevicePluginEnablementStoreError.self) {
            try await store.loadDisabledPluginIDs()
        }
        // A bad file is kept as is: the host does not overwrite it with any default list.
        #expect(try Data(contentsOf: fileURL) == corrupt)
    }
}
