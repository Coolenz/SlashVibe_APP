import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Cross-launch software update state (JSON, Updates/software-update-state.json, atomic write).
/// Missing file = first-install semantics (nil); a corrupted one is thrown as an unreadable error, and the caller decides whether to keep staging.
public struct FileSoftwareUpdateStateStore: SoftwareUpdateStateStore {
    private let fileURL: URL

    public init(fileURL: URL = UpdateStagingPaths.updatesDirectoryURL()
        .appendingPathComponent("software-update-state.json", isDirectory: false)) {
        self.fileURL = fileURL
    }

    public func load() async throws -> SoftwareUpdatePersistedState? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode(SoftwareUpdatePersistedState.self, from: data)
        } catch {
            throw FileSoftwareUpdateStateStoreError.unreadable(error.localizedDescription)
        }
    }

    public func save(_ state: SoftwareUpdatePersistedState) async throws {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw FileSoftwareUpdateStateStoreError.unwritable(error.localizedDescription)
        }
    }
}

enum FileSoftwareUpdateStateStoreError: Error, Sendable, Equatable {
    case unreadable(String)
    case unwritable(String)
}
