import Darwin
import Foundation
import Testing
@testable import SlashVibeDeviceRuntimeCore

@Suite(.serialized)
struct POSIXExclusiveFileLeaseTests {
    @Test
    func samePathRejectsSecondOwnerAndCloseAllowsReacquire() throws {
        let fixture = try ExclusiveLeaseFixture()
        defer { fixture.remove() }

        let first = try POSIXExclusiveFileLease.acquire(lockURL: fixture.firstLockURL)
        #expect(posixLeaseMode(fixture.directory) == 0o700)
        #expect(posixLeaseMode(fixture.firstLockURL) == 0o600)
        #expect(throws: POSIXExclusiveFileLeaseError.ownershipUnavailable) {
            try POSIXExclusiveFileLease.acquire(lockURL: fixture.firstLockURL)
        }

        first.release()
        let replacement = try POSIXExclusiveFileLease.acquire(lockURL: fixture.firstLockURL)
        replacement.release()
    }

    @Test
    func differentPathsDoNotConflict() throws {
        let fixture = try ExclusiveLeaseFixture()
        defer { fixture.remove() }

        let first = try POSIXExclusiveFileLease.acquire(lockURL: fixture.firstLockURL)
        let second = try POSIXExclusiveFileLease.acquire(lockURL: fixture.secondLockURL)

        first.release()
        second.release()
    }

    @Test
    func symlinkedDirectoryAndLockFailClosed() throws {
        let fixture = try ExclusiveLeaseFixture()
        defer { fixture.remove() }
        let target = fixture.root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: fixture.directory,
            withDestinationURL: target
        )

        #expect(throws: POSIXExclusiveFileLeaseError.self) {
            try POSIXExclusiveFileLease.acquire(lockURL: fixture.firstLockURL)
        }

        try FileManager.default.removeItem(at: fixture.directory)
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        let lockTarget = fixture.directory.appendingPathComponent("target.lock")
        try Data().write(to: lockTarget)
        try FileManager.default.createSymbolicLink(
            at: fixture.firstLockURL,
            withDestinationURL: lockTarget
        )

        #expect(throws: POSIXExclusiveFileLeaseError.lockOpenFailed(ELOOP)) {
            try POSIXExclusiveFileLease.acquire(lockURL: fixture.firstLockURL)
        }
    }

    /// Two copies drifting apart is what this guards: lock file name, permission bits and error classification must agree.
    /// Source: docs/architecture/naming.md "Code that must stay in two places".
    @Test
    func runtimeCoreAndInfrastructureCopiesAreIdentical() throws {
        let runtimeCore = try sourceFile("Sources/SlashVibeDeviceRuntimeCore/FirmwareUpdate/POSIXExclusiveFileLease.swift")
        let infrastructure = try sourceFile("Sources/SlashVibeInfrastructure/HostEnvironment/POSIXExclusiveFileLease.swift")

        #expect(runtimeCore == infrastructure)
    }

    private func sourceFile(_ path: String) throws -> Data {
        let testsDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try Data(contentsOf: testsDirectory.deletingLastPathComponent().appending(path: path))
    }
}

struct ExclusiveLeaseFixture {
    let root: URL
    let directory: URL
    let firstLockURL: URL
    let secondLockURL: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-exclusive-\(UUID().uuidString.prefix(8))", isDirectory: true)
        directory = root.appendingPathComponent("runtime", isDirectory: true)
        firstLockURL = directory.appendingPathComponent("first.lock")
        secondLockURL = directory.appendingPathComponent("second.lock")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func posixLeaseMode(_ url: URL) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}
