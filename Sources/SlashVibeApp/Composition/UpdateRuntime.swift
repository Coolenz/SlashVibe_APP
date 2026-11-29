import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication

/// Lifecycle host of the update services: start = the software update startup sequence (including the scheduled check) + the scheduled firmware verdict;
/// suspend = stop all timers and clear the badge (in-progress installs/transfers are not interrupted — device writes cannot be torn down midway,
/// and the download itself can resume from a breakpoint). Isomorphic with AgentMonitoringRuntime and driven by RuntimeActivationGate.
@MainActor
final class UpdateRuntime {
    private let software: SoftwareUpdateCoordinator
    private let remote: DeviceFirmwareRemoteUpdateFlow
    private let badgeStore: UpdateBadgeStore
    private let checkInterval: Duration
    private var softwareStartTask: Task<Void, Never>?
    private var firmwareCycleTask: Task<Void, Never>?

    init(
        software: SoftwareUpdateCoordinator,
        remote: DeviceFirmwareRemoteUpdateFlow,
        badgeStore: UpdateBadgeStore,
        checkInterval: Duration
    ) {
        self.software = software
        self.remote = remote
        self.badgeStore = badgeStore
        self.checkInterval = checkInterval
    }

    func start() {
        badgeStore.setServicesActive(true)
        softwareStartTask = Task { [software] in
            await software.start()
        }
        let interval = checkInterval
        firmwareCycleTask = Task { [remote] in
            await remote.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await remote.refresh()
            }
        }
    }

    func suspend() {
        badgeStore.setServicesActive(false)
        softwareStartTask?.cancel()
        softwareStartTask = nil
        firmwareCycleTask?.cancel()
        firmwareCycleTask = nil
        Task { [software] in
            await software.stop()
        }
    }
}
