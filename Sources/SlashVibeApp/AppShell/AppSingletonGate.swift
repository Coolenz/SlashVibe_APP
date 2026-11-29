import AppKit
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

@MainActor
protocol RunningApplication: AnyObject {
    var processIdentifier: pid_t { get }
    var bundleIdentifier: String? { get }
    @discardableResult func activateExistingInstance() -> Bool
}

extension NSRunningApplication: RunningApplication {
    func activateExistingInstance() -> Bool {
        activate(options: [.activateAllWindows])
    }
}

final class AppRuntimeOwnership: @unchecked Sendable {
    private let releaseOwnership: @Sendable () -> Void

    init(releaseOwnership: @escaping @Sendable () -> Void) {
        self.releaseOwnership = releaseOwnership
    }

    deinit {
        releaseOwnership()
    }
}

struct AppOwnedRuntime<Root> {
    let root: Root
    let ownership: AppRuntimeOwnership
}

@MainActor
struct AppSingletonGate {
    typealias OwnershipAcquirer = @Sendable (URL) throws -> AppRuntimeOwnership

    let runningApplicationsProvider: (String) -> [any RunningApplication]
    let acquireOwnership: OwnershipAcquirer
    let logger: (String) -> Void

    init(
        runningApplicationsProvider: @escaping (String) -> [any RunningApplication] = {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0)
        },
        acquireOwnership: @escaping OwnershipAcquirer = { lockURL in
            let lease = try POSIXExclusiveFileLease.acquire(lockURL: lockURL)
            return AppRuntimeOwnership { lease.release() }
        },
        logger: @escaping (String) -> Void = { SlashVibeLog.log($0, category: .ui) }
    ) {
        self.runningApplicationsProvider = runningApplicationsProvider
        self.acquireOwnership = acquireOwnership
        self.logger = logger
    }

    func prepare<Root>(
        bundleIdentifier: String?,
        lockURL: URL = Self.runtimeLockURL(),
        currentProcessIdentifier: pid_t = ProcessInfo.processInfo.processIdentifier,
        makeRoot: () -> Root
    ) throws -> AppOwnedRuntime<Root>? {
        do {
            let ownership = try acquireOwnership(lockURL)
            return AppOwnedRuntime(root: makeRoot(), ownership: ownership)
        } catch POSIXExclusiveFileLeaseError.ownershipUnavailable {
            activateExistingOwner(
                bundleIdentifier: bundleIdentifier,
                currentProcessIdentifier: currentProcessIdentifier
            )
            return nil
        }
    }

    func prepareForLaunch<Root>(
        launchRole: AppLaunchRole,
        bundleIdentifier: String?,
        lockURL: URL = Self.runtimeLockURL(),
        currentProcessIdentifier: pid_t = ProcessInfo.processInfo.processIdentifier,
        makeRoot: () -> Root
    ) throws -> AppOwnedRuntime<Root>? {
        if launchRole == .testHost {
            return AppOwnedRuntime(
                root: makeRoot(),
                ownership: AppRuntimeOwnership {}
            )
        }
        return try prepare(
            bundleIdentifier: bundleIdentifier,
            lockURL: lockURL,
            currentProcessIdentifier: currentProcessIdentifier,
            makeRoot: makeRoot
        )
    }

    static func runtimeLockURL(
        applicationSupportDirectory: URL = AppSupportPaths.applicationSupportDirectory()
    ) -> URL {
        AppSupportPaths.runtimeDirectory(in: applicationSupportDirectory)
            .appendingPathComponent("app-runtime.lock", isDirectory: false)
    }

    private func activateExistingOwner(
        bundleIdentifier: String?,
        currentProcessIdentifier: pid_t
    ) {
        guard let bundleIdentifier = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleIdentifier.isEmpty else {
            logger("app runtime is already owned; bundle identifier is unavailable")
            return
        }

        let otherInstances = runningApplicationsProvider(bundleIdentifier)
            .filter { $0.processIdentifier != currentProcessIdentifier }
        if let owner = otherInstances.first {
            _ = owner.activateExistingInstance()
            logger("activated existing app runtime owner pid=\(owner.processIdentifier)")
        } else {
            logger("app runtime is already owned but no activatable instance was found")
        }
    }
}
