import Foundation

/// Location of the shared device protocol vectors. The vectors are in `Tests/Fixtures/DeviceProtocols/`, outside the synced group,
/// and the path is resolved from the repository checkout location, not as a bundle resource.
enum DeviceProtocolFixturePaths {
    /// `Tests/Fixtures/DeviceProtocols/<fileName>`
    static func url(named fileName: String) -> URL {
        URL(fileURLWithPath: #filePath)
            // Tests/SlashVibeTests/Support/<this file>: four levels up is the repository root
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tests", isDirectory: true)
            .appendingPathComponent("Fixtures", isDirectory: true)
            .appendingPathComponent("DeviceProtocols", isDirectory: true)
            .appendingPathComponent(fileName)
    }
}
