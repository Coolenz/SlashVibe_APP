import Foundation

/// Update package staging directory: `<App data directory>/Updates/` (`AppSupportPaths.root`).
/// Package files are content-addressed (file name = the sha256 declared in the manifest), and `<sha256>.part` is a resume fragment;
/// after version verification passes, the caller cleans up the whole directory, to avoid cross-version leftovers occupying disk.
public enum UpdateStagingPaths {
    public static func updatesDirectoryURL(fileManager: FileManager = .default) -> URL {
        AppSupportPaths.root(fileManager: fileManager)
            .appendingPathComponent("Updates", isDirectory: true)
    }

    public static func removeAllStagedFiles(fileManager: FileManager = .default) throws {
        let directory = updatesDirectoryURL(fileManager: fileManager)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.removeItem(at: directory)
    }
}
