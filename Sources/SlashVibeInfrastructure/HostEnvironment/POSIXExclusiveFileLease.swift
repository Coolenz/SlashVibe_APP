// Mirror copy: Sources/SlashVibeDeviceRuntimeCore/FirmwareUpdate/ and Sources/SlashVibeInfrastructure/HostEnvironment/
// hold byte-identical POSIXExclusiveFileLease.swift files. DeviceRuntimeCore cannot import Infrastructure, and the App process cannot import
// DeviceRuntimeCore, so one copy stays in each place. A change to either copy must be made to the other; POSIXExclusiveFileLeaseTests compares the two.
import Darwin
import Foundation
import SlashVibeDeviceProtocols

public enum POSIXExclusiveFileLeaseError: Error, Sendable, Equatable {
    case directoryPreparationFailed(Int32)
    case invalidDirectory
    case lockOpenFailed(Int32)
    case lockPermissionFailed(Int32)
    case invalidLockFile
    case ownershipUnavailable
    case lockAcquireFailed(Int32)
}

public final class POSIXExclusiveFileLease: @unchecked Sendable {
    public let lockURL: URL

    private let lock = NSLock()
    private var descriptor: Int32

    private init(lockURL: URL, descriptor: Int32) {
        self.lockURL = lockURL
        self.descriptor = descriptor
    }

    public static func acquire(
        lockURL: URL,
        fileManager: FileManager = .default,
        ownerUserID: uid_t = geteuid()
    ) throws -> POSIXExclusiveFileLease {
        let parent = lockURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(
                at: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw POSIXExclusiveFileLeaseError.directoryPreparationFailed(errno)
        }

        let parentFD = Darwin.open(
            parent.path,
            O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY
        )
        guard parentFD >= 0 else {
            throw POSIXExclusiveFileLeaseError.directoryPreparationFailed(errno)
        }
        defer { Darwin.close(parentFD) }
        guard fchmod(parentFD, 0o700) == 0 else {
            throw POSIXExclusiveFileLeaseError.directoryPreparationFailed(errno)
        }
        var parentStatus = stat()
        guard fstat(parentFD, &parentStatus) == 0,
              parentStatus.st_uid == ownerUserID,
              parentStatus.st_mode & S_IFMT == S_IFDIR,
              parentStatus.st_mode & 0o077 == 0 else {
            throw POSIXExclusiveFileLeaseError.invalidDirectory
        }

        let descriptor = Darwin.open(
            lockURL.path,
            O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard descriptor >= 0 else {
            throw POSIXExclusiveFileLeaseError.lockOpenFailed(errno)
        }
        do {
            guard fchmod(descriptor, 0o600) == 0 else {
                throw POSIXExclusiveFileLeaseError.lockPermissionFailed(errno)
            }
            var lockStatus = stat()
            guard fstat(descriptor, &lockStatus) == 0,
                  lockStatus.st_uid == ownerUserID,
                  lockStatus.st_mode & S_IFMT == S_IFREG,
                  lockStatus.st_mode & 0o077 == 0 else {
                throw POSIXExclusiveFileLeaseError.invalidLockFile
            }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                if code == EWOULDBLOCK || code == EAGAIN {
                    throw POSIXExclusiveFileLeaseError.ownershipUnavailable
                }
                throw POSIXExclusiveFileLeaseError.lockAcquireFailed(code)
            }
            return POSIXExclusiveFileLease(lockURL: lockURL, descriptor: descriptor)
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    public func release() {
        let descriptor = lock.withLock { () -> Int32 in
            let current = self.descriptor
            self.descriptor = -1
            return current
        }
        guard descriptor >= 0 else { return }
        _ = flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }

    deinit {
        release()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
