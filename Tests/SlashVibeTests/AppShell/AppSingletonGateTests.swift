import Darwin
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeApp

@Suite("AppSingletonGate")
struct AppSingletonGateTests {
    @Test
    @MainActor
    func firstOwnerBuildsCompositionAndRetainsOwnership() throws {
        let owner = OwnershipReleaseRecorder()
        var makeRootCount = 0
        let gate = AppSingletonGate(
            runningApplicationsProvider: { _ in [] },
            acquireOwnership: { _ in
                AppRuntimeOwnership { owner.recordRelease() }
            },
            logger: { _ in }
        )

        var runtime: AppOwnedRuntime<String>? = try gate.prepare(
            bundleIdentifier: "com.slashvibe.desktop",
            currentProcessIdentifier: 100
        ) {
            makeRootCount += 1
            return "root"
        }

        #expect(runtime?.root == "root")
        #expect(makeRootCount == 1)
        #expect(owner.releaseCount == 0)
        runtime = nil
        #expect(owner.releaseCount == 1)
    }

    @Test
    @MainActor
    func losingOwnerActivatesExistingInstanceWithoutBuildingComposition() throws {
        let current = MockRunningApplication(processIdentifier: 100)
        let existing = MockRunningApplication(processIdentifier: 200)
        var makeRootCount = 0
        let gate = AppSingletonGate(
            runningApplicationsProvider: { _ in [current, existing] },
            acquireOwnership: { _ in
                throw POSIXExclusiveFileLeaseError.ownershipUnavailable
            },
            logger: { _ in }
        )

        let runtime: AppOwnedRuntime<String>? = try gate.prepare(
            bundleIdentifier: "com.slashvibe.desktop",
            currentProcessIdentifier: 100
        ) {
            makeRootCount += 1
            return "must-not-build"
        }

        #expect(runtime == nil)
        #expect(makeRootCount == 0)
        #expect(current.activateCallCount == 0)
        #expect(existing.activateCallCount == 1)
    }

    @Test
    @MainActor
    func unexpectedLockFailurePropagatesWithoutBuildingComposition() {
        var makeRootCount = 0
        let gate = AppSingletonGate(
            runningApplicationsProvider: { _ in [] },
            acquireOwnership: { _ in
                throw POSIXExclusiveFileLeaseError.lockOpenFailed(EACCES)
            },
            logger: { _ in }
        )

        #expect(throws: POSIXExclusiveFileLeaseError.lockOpenFailed(EACCES)) {
            let _: AppOwnedRuntime<String>? = try gate.prepare(
                bundleIdentifier: "com.slashvibe.desktop"
            ) {
                makeRootCount += 1
                return "must-not-build"
            }
        }
        #expect(makeRootCount == 0)
    }

    @Test
    @MainActor
    func sharedTestActionRoleSkipsOwnershipAndScreenStartup() throws {
        let launchRole = AppLaunchRole.resolve(
            environment: ["SLASHVIBE_TEST_HOST": "1"]
        )
        let acquireRecorder = OwnershipAcquireRecorder()
        var screenStartCount = 0
        let gate = AppSingletonGate(
            runningApplicationsProvider: { _ in [] },
            acquireOwnership: { _ in
                acquireRecorder.recordAcquire()
                throw POSIXExclusiveFileLeaseError.ownershipUnavailable
            },
            logger: { _ in }
        )

        let runtime: AppOwnedRuntime<String>? = try gate.prepareForLaunch(
            launchRole: launchRole,
            bundleIdentifier: "com.slashvibe.desktop",
            makeRoot: { "test-root" }
        )
        RuntimeBootstrap.start(
            launchRole: launchRole,
            startScreen: { screenStartCount += 1 }
        )

        #expect(runtime?.root == "test-root")
        #expect(acquireRecorder.acquireCount == 0)
        #expect(screenStartCount == 0)
    }
}

@MainActor
private final class MockRunningApplication: RunningApplication {
    let processIdentifier: pid_t
    let bundleIdentifier: String? = "com.slashvibe.desktop"
    private(set) var activateCallCount = 0

    init(processIdentifier: pid_t) {
        self.processIdentifier = processIdentifier
    }

    func activateExistingInstance() -> Bool {
        activateCallCount += 1
        return true
    }
}

private final class OwnershipReleaseRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var releaseCount: Int { lock.withLock { count } }

    func recordRelease() {
        lock.withLock { count += 1 }
    }
}

private final class OwnershipAcquireRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var acquireCount: Int { lock.withLock { count } }

    func recordAcquire() {
        lock.withLock { count += 1 }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
