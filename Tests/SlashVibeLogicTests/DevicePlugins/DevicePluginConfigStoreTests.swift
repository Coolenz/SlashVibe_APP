import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

@Suite
struct DevicePluginConfigStoreTests {
    private func makeStore() -> (store: DevicePluginConfigStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-plugin-config-store-\(UUID().uuidString)", isDirectory: true)
        return (DevicePluginConfigStore(configDirectory: directory), directory)
    }

    @Test
    func roundtripPersistsValues() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let values: [String: DevicePluginConfigValue] = [
            "greeting": .string("hello"),
            "volume": .number(5),
            "on": .boolean(true),
        ]
        try await store.save(pluginID: "a.b", values: values)
        #expect(try await store.load(pluginID: "a.b") == values)
    }

    @Test
    func missingFileLoadsNil() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try await store.load(pluginID: "a.b") == nil)
    }

    @Test
    func saveTightensPermissions() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.save(pluginID: "a.b", values: ["k": .string("v")])

        // Secrets and configuration share one file (ADR 0007 decision 4): file 0600, directory 0700.
        let fileAttributes = try FileManager.default.attributesOfItem(
            atPath: store.fileURL(pluginID: "a.b").path)
        #expect((fileAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test
    func corruptFileThrowsUnreadableWithoutValueLeak() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = store.fileURL(pluginID: "a.b")
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: fileURL)
        await #expect(throws: DevicePluginConfigStoreError.self) {
            _ = try await store.load(pluginID: "a.b")
        }
    }

    @Test
    func overwriteSaveReplacesValues() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await store.save(pluginID: "a.b", values: ["k": .string("old"), "dropped": .string("x")])
        try await store.save(pluginID: "a.b", values: ["k": .string("new")])
        #expect(try await store.load(pluginID: "a.b") == ["k": .string("new")])
    }

    @Test
    func fileURLLayoutIsPinned() {
        let (store, directory) = makeStore()
        let url = store.fileURL(pluginID: "com.slashvibe.lab.echo")
        #expect(url.lastPathComponent == "com.slashvibe.lab.echo.json")
        #expect(url.deletingLastPathComponent() == directory)
    }

    @Test
    func valueCodablePinsScalarTypes() throws {
        let decoded = try JSONDecoder().decode(
            [String: DevicePluginConfigValue].self,
            from: Data(#"{"flag":true,"count":1,"name":"x"}"#.utf8))
        // Pins the type-check order: true is not swallowed into a number by the NSNumber bridge.
        #expect(decoded["flag"] == .boolean(true))
        #expect(decoded["count"] == .number(1))
        #expect(decoded["name"] == .string("x"))

        let encoded = String(decoding: try JSONEncoder().encode([
            "flag": DevicePluginConfigValue.boolean(true),
            "count": DevicePluginConfigValue.number(1),
            "name": DevicePluginConfigValue.string("x"),
        ]), as: UTF8.self)
        #expect(encoded.contains(#""count":1"#) && !encoded.contains("1.0"))
    }
}
