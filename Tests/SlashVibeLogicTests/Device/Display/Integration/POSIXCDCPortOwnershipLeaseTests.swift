import Foundation
import Testing
@testable import SlashVibeDeviceRuntimeCore

/// The port ownership lease against another process for real: while the lease is held, a second process cannot lock the lock file the
/// engineering sender also uses, and after the release it can. That process is the operating system's, so this sits in the integration
/// layer; how the connection claims and releases the lease is `POSIXCDCConnectionExclusivityTests`, in the unit layer.
@Suite
struct POSIXCDCPortOwnershipLeaseTests {
    @Test
    func advisoryLockIsCompatibleWithEngineeringSenderRecordLock() throws {
        let directory = makeLockDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lease = try POSIXCDCPortOwnershipLease.acquire(
            portPath: testPath,
            lockDirectory: directory
        )

        #expect(!subprocessCanAcquireRecordLock(at: lease.lockFileURL))
        lease.release()
        #expect(subprocessCanAcquireRecordLock(at: lease.lockFileURL))
    }

    private func makeLockDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("slashvibe-cdc-lock-tests-\(UUID().uuidString)", isDirectory: true)
    }

    private func subprocessCanAcquireRecordLock(at url: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            "import fcntl,sys; f=open(sys.argv[1], 'a+');\ntry:\n fcntl.lockf(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB); raise SystemExit(0)\nexcept BlockingIOError:\n raise SystemExit(1)",
            url.path,
        ]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            Issue.record("could not run record-lock compatibility probe: \(error)")
            return false
        }
    }

    private var testPath: String { "/dev/test-slashvibe-screen" }
}
