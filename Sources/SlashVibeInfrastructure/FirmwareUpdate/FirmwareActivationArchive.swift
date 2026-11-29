import Darwin
import Foundation

/// The user actively ends a failed task: the original record is archived as is, not written as "upgrade succeeded", and the device is not operated.
enum FirmwareActivationArchive {
    static func move(_ source: URL) throws {
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let directory = source.deletingLastPathComponent().appendingPathComponent("Archived", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let destination = directory.appendingPathComponent("user-ended-\(UUID().uuidString)-\(source.lastPathComponent)")
        // Atomic move within the same file system; a corrupted JSON is also kept as is, to avoid a parse failure causing a permanent lock.
        guard rename(source.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        for url in [directory, source.deletingLastPathComponent()] {
            let fd = open(url.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}
