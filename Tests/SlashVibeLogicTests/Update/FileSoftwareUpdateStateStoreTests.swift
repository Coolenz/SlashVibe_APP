import Foundation
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

@Suite
struct FileSoftwareUpdateStateStoreTests {
    private func makeFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-state-\(UUID().uuidString).json")
    }

    /// A missing file = first-install semantics (nil), not an error.
    @Test
    func missingFileLoadsNil() async throws {
        let store = FileSoftwareUpdateStateStore(fileURL: makeFileURL())
        let loaded = try await store.load()
        #expect(loaded == nil)
    }

    /// Corruption is thrown as an unreadable error; the caller decides whether to keep the staging.
    @Test
    func corruptedFileThrowsUnreadable() async throws {
        let fileURL = makeFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try Data("not-json{{".utf8).write(to: fileURL)
        let store = FileSoftwareUpdateStateStore(fileURL: fileURL)
        await #expect(throws: FileSoftwareUpdateStateStoreError.self) {
            _ = try await store.load()
        }
    }

    @Test
    func saveRoundTripsAndOverwritesAtomically() async throws {
        let fileURL = makeFileURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = FileSoftwareUpdateStateStore(fileURL: fileURL)

        let first = SoftwareUpdatePersistedState(
            stagedAppDownload: .init(version: "0.4.0", sha256: String(repeating: "a", count: 64)))
        try await store.save(first)
        #expect(try await store.load() == first)

        let second = SoftwareUpdatePersistedState()
        try await store.save(second)
        #expect(try await store.load() == second)
    }
}
