import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
final class ScreenSettingsModel: ObservableObject {
    @Published private(set) var snapshot = ScreenSettingsSyncSnapshot.reconnecting
    @Published private(set) var soundAssetBusySlot: ScreenSoundSlot?
    @Published private(set) var soundAssetOperationFailed = false
    @Published private(set) var supportsSoundAssets = false

    private let coordinator: ScreenSettingsCoordinator
    private var settingsTask: Task<Void, Never>?

    init(coordinator: ScreenSettingsCoordinator) {
        self.coordinator = coordinator
    }

    func start() async {
        let snapshots = await coordinator.makeSnapshotStream()
        await coordinator.reload()
        for await next in snapshots {
            guard !Task.isCancelled else { return }
            snapshot = next
            supportsSoundAssets = await coordinator.soundAssetsAvailable()
        }
    }

    func update(_ transform: (inout ScreenSettingsValues) -> Void) {
        guard var draft = snapshot.draft, canEdit else { return }
        transform(&draft)
        snapshot = ScreenSettingsSyncSnapshot(
            phase: .loaded,
            authoritative: snapshot.authoritative,
            draft: draft,
            pendingRequestID: nil,
            failure: nil
        )
        let updatedDraft = draft
        enqueue { coordinator in
            await coordinator.updateDraft(updatedDraft)
        }
    }

    func save() {
        let draft = snapshot.draft
        enqueue { coordinator in
            if let draft { await coordinator.updateDraft(draft) }
            await coordinator.save()
        }
    }

    func reload() {
        enqueue { coordinator in await coordinator.reload() }
    }

    /// Brightness send entry (always-shown row in the device chapter): idempotent push, and the coordinator records the desired value and redelivers when unreachable or in flight.
    func setBrightness(_ percent: UInt8) {
        enqueue { coordinator in await coordinator.setBrightness(percent) }
    }

    func uploadSoundAsset(slot: ScreenSoundSlot, from url: URL) {
        enqueueSoundAsset(slot: slot) { coordinator in
            await coordinator.uploadSoundAsset(slot: slot, from: url)
        }
    }

    func clearSoundAsset(slot: ScreenSoundSlot) {
        enqueueSoundAsset(slot: slot) { coordinator in
            await coordinator.clearSoundAsset(slot: slot)
        }
    }

    func waitForPendingOperations() async {
        await settingsTask?.value
    }

    var canEdit: Bool { snapshot.phase == .loaded || snapshot.phase == .error }

    var hasChanges: Bool {
        guard let authoritative = snapshot.authoritative?.values,
              let draft = snapshot.draft else { return false }
        return authoritative != draft
    }

    private func enqueue(
        _ operation: @escaping @Sendable (ScreenSettingsCoordinator) async -> Void
    ) {
        let previous = settingsTask
        let coordinator = coordinator
        settingsTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation(coordinator)
        }
    }

    private func enqueueSoundAsset(
        slot: ScreenSoundSlot,
        _ operation: @escaping @Sendable (ScreenSettingsCoordinator) async -> Bool
    ) {
        guard soundAssetBusySlot == nil else { return }
        soundAssetBusySlot = slot
        soundAssetOperationFailed = false
        let previous = settingsTask
        let coordinator = coordinator
        settingsTask = Task { @MainActor [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let succeeded = await operation(coordinator)
            self?.soundAssetBusySlot = nil
            self?.soundAssetOperationFailed = !succeeded
        }
    }
}
