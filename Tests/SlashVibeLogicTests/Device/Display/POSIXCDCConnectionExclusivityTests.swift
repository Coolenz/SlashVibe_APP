import Darwin
import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct POSIXCDCConnectionExclusivityTests {
    @Test
    func successfulOpenClaimsExclusiveAccessBeforeConfiguration() async throws {
        let fake = FakePOSIXCDCSystemCalls()
        let directory = makeLockDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let connection = makeConnection(fake, lockDirectory: directory)

        try await connection.open()

        #expect(fake.events == [
            .open(testPath),
            .setExclusive(10),
            .configureRawMode(10),
            .setDTRAndRTS(10),
            .flushInput(10),
        ])
        await connection.close()
    }

    @Test(arguments: [StageFailure.open(ENOENT), .exclusive(EBUSY), .rawMode(EIO), .modemControl(EIO)])
    func stageFailureClosesTheDescriptorAndReleasesTheAdvisoryLock(_ failure: StageFailure) async {
        let directory = makeLockDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = failure.fake
        let connection = makeConnection(fake, lockDirectory: directory)

        do {
            try await connection.open()
            Issue.record("\(failure) should reject the connection")
        } catch let error as POSIXCDCConnectionError {
            #expect(error == failure.expectedError(path: testPath))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(fake.events == failure.expectedEvents(path: testPath))

        // The failure path must release the lease: the next holder can open the same path.
        let succeeding = FakePOSIXCDCSystemCalls()
        let replacement = makeConnection(succeeding, lockDirectory: directory)
        do {
            try await replacement.open()
        } catch {
            Issue.record("replacement should acquire the released endpoint: \(error)")
        }
        #expect(succeeding.openCount == 1)
        await replacement.close()
    }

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

    @Test
    func lockNameMatchesEngineeringSenderFixture() {
        let canonicalPath = "/dev/cu.test-screen"

        #expect(
            POSIXCDCPortOwnershipLease.lockFileName(forCanonicalPath: canonicalPath)
                == "slashvibe-screen-cdc-cu.test-screen-5924f3c5de8039586aabbffb49f7f012e46c931c18c33752c13085ba49f28fdf.lock"
        )
    }

    @Test
    func secondOwnerForSamePathIsRejectedBeforePhysicalOpen() async throws {
        let fake = FakePOSIXCDCSystemCalls()
        let directory = makeLockDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = makeConnection(fake, lockDirectory: directory)
        let second = makeConnection(fake, lockDirectory: directory)

        try await first.open()
        do {
            try await second.open()
            Issue.record("second owner should not acquire the same physical endpoint")
        } catch let error as POSIXCDCConnectionError {
            guard case .advisoryLockFailed(let path, EBUSY) = error else {
                Issue.record("unexpected advisory lock error: \(error)")
                await first.close()
                return
            }
            #expect(path == testPath)
        }

        #expect(fake.openCount == 1)
        await first.close()
    }

    @Test(arguments: [
        ("/dev/test-slashvibe-screen", "/dev/test-slashvibe-screen-other"),
        ("/virtual/screen-a/cu.slashvibe", "/virtual/screen-b/cu.slashvibe"),
    ])
    func differentCanonicalPathsDoNotShareAnAdvisoryLock(_ firstPath: String, _ secondPath: String) async throws {
        let fake = FakePOSIXCDCSystemCalls()
        let directory = makeLockDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = makeConnection(fake, path: firstPath, lockDirectory: directory)
        let second = makeConnection(fake, path: secondPath, lockDirectory: directory)

        try await first.open()
        try await second.open()

        #expect(fake.openCount == 2)
        await first.close()
        await second.close()
    }

    @Test
    func closeAndDeinitReleaseTheDescriptorAndTheAdvisoryLock() async throws {
        let directory = makeLockDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Explicit close: the same path can be opened again, and both times exclusivity is obtained.
        let closing = FakePOSIXCDCSystemCalls()
        let first = makeConnection(closing, lockDirectory: directory)
        try await first.open()
        await first.close()
        let second = makeConnection(closing, lockDirectory: directory)
        try await second.open()
        await second.close()
        #expect(closing.openCount == 2 && closing.exclusiveCount == 2)

        // deinit: without an explicit close the descriptor is still closed and the lease released.
        let deinitializing = FakePOSIXCDCSystemCalls()
        var third: POSIXCDCConnection? = makeConnection(deinitializing, lockDirectory: directory)
        try await third?.open()
        third = nil

        let replacement = makeConnection(deinitializing, lockDirectory: directory)
        try await replacement.open()
        #expect(deinitializing.closedDescriptors.first == 10)
        await replacement.close()
    }

    /// Each of the four connection stages fails once: all must return a typed error and go through the same descriptor-close and lease-release path.
    enum StageFailure: Sendable {
        case open(Int32)
        case exclusive(Int32)
        case rawMode(Int32)
        case modemControl(Int32)

        var fake: FakePOSIXCDCSystemCalls {
            switch self {
            case .open(let code):
                return FakePOSIXCDCSystemCalls(openError: code)
            case .exclusive(let code):
                return FakePOSIXCDCSystemCalls(exclusiveError: code)
            case .rawMode(let code):
                return FakePOSIXCDCSystemCalls(rawModeError: code)
            case .modemControl(let code):
                return FakePOSIXCDCSystemCalls(modemControlError: code)
            }
        }

        func expectedError(path: String) -> POSIXCDCConnectionError {
            switch self {
            case .open:
                return .openFailed(path)
            case .exclusive(let code):
                return .exclusiveAccessFailed(path, code)
            case .rawMode(let code), .modemControl(let code):
                return .configureFailed(code)
            }
        }

        func expectedEvents(path: String) -> [FakePOSIXCDCSystemCalls.Event] {
            let descriptor: Int32 = 10
            switch self {
            case .open:
                return [.open(path)]
            case .exclusive:
                return [.open(path), .setExclusive(descriptor), .close(descriptor)]
            case .rawMode:
                return [
                    .open(path), .setExclusive(descriptor), .configureRawMode(descriptor), .close(descriptor),
                ]
            case .modemControl:
                return [
                    .open(path), .setExclusive(descriptor), .configureRawMode(descriptor),
                    .setDTRAndRTS(descriptor), .close(descriptor),
                ]
            }
        }
    }

    private func makeConnection(
        _ fake: FakePOSIXCDCSystemCalls,
        path: String? = nil,
        lockDirectory: URL? = nil
    ) -> POSIXCDCConnection {
        POSIXCDCConnection(
            path: path ?? testPath,
            systemCalls: fake.systemCalls,
            startsReadLoop: false,
            ownershipLeaseDirectory: lockDirectory ?? makeLockDirectory()
        )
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

final class FakePOSIXCDCSystemCalls: @unchecked Sendable {
    enum Event: Equatable {
        case open(String)
        case setExclusive(Int32)
        case configureRawMode(Int32)
        case setDTRAndRTS(Int32)
        case flushInput(Int32)
        case close(Int32)
    }

    private let lock = NSLock()
    private let openError: Int32?
    private let exclusiveError: Int32?
    private let rawModeError: Int32?
    private let modemControlError: Int32?
    private var nextDescriptor: Int32 = 10
    private var storedEvents: [Event] = []

    init(
        openError: Int32? = nil,
        exclusiveError: Int32? = nil,
        rawModeError: Int32? = nil,
        modemControlError: Int32? = nil
    ) {
        self.openError = openError
        self.exclusiveError = exclusiveError
        self.rawModeError = rawModeError
        self.modemControlError = modemControlError
    }

    var events: [Event] { lock.withLock { storedEvents } }
    var openCount: Int { events.filter { if case .open = $0 { true } else { false } }.count }
    var exclusiveCount: Int { events.filter { if case .setExclusive = $0 { true } else { false } }.count }
    var closedDescriptors: [Int32] {
        events.compactMap { event in
            guard case .close(let descriptor) = event else { return nil }
            return descriptor
        }
    }

    var systemCalls: POSIXCDCSystemCalls {
        POSIXCDCSystemCalls(
            open: { [self] path in
                lock.withLock {
                    storedEvents.append(.open(path))
                    if let openError {
                        return (-1, openError)
                    }
                    defer { nextDescriptor += 1 }
                    return (nextDescriptor, nil)
                }
            },
            setExclusive: { [self] descriptor in
                lock.withLock { storedEvents.append(.setExclusive(descriptor)) }
                return exclusiveError
            },
            configureRawMode: { [self] descriptor in
                lock.withLock { storedEvents.append(.configureRawMode(descriptor)) }
                return rawModeError
            },
            setDTRAndRTS: { [self] descriptor in
                lock.withLock { storedEvents.append(.setDTRAndRTS(descriptor)) }
                return modemControlError
            },
            flushInput: { [self] descriptor in
                lock.withLock { storedEvents.append(.flushInput(descriptor)) }
            },
            close: { [self] descriptor in
                lock.withLock { storedEvents.append(.close(descriptor)) }
            }
        )
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
