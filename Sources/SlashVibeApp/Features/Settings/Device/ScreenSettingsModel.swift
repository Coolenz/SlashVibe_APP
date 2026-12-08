import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
final class ScreenSettingsModel: ObservableObject {
    @Published private(set) var snapshot = ScreenSettingsSyncSnapshot.reconnecting

    private let coordinator: ScreenSettingsCoordinator
    private var settingsTask: Task<Void, Never>?
    private var speakerVolumeInput: (basisPoints: UInt16, generation: EndpointBindingGeneration)?
    private var speakerVolumeDebounce: Task<Void, Never>?

    init(coordinator: ScreenSettingsCoordinator) {
        self.coordinator = coordinator
    }

    func start() async {
        let snapshots = await coordinator.makeSnapshotStream()
        await coordinator.reload()
        for await next in snapshots {
            guard !Task.isCancelled else { return }
            snapshot = next
        }
    }

    func update(_ transform: (inout ScreenSettingsValues) -> Void) {
        guard var draft = snapshot.draft, canEdit else { return }
        transform(&draft)
        snapshot = ScreenSettingsSyncSnapshot(
            phase: .loaded,
            authoritative: snapshot.authoritative,
            draft: draft,
            pendingRequestID: snapshot.pendingRequestID,
            failure: nil,
            speakerVolume: snapshot.speakerVolume,
            speakerVolumeBindingGeneration: snapshot.speakerVolumeBindingGeneration,
            speakerVolumeFailure: snapshot.speakerVolumeFailure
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

    func setSpeakerVolume(_ basisPoints: UInt16) {
        guard let generation = snapshot.speakerVolumeBindingGeneration else { return }
        speakerVolumeInput = (basisPoints, generation)
        speakerVolumeDebounce?.cancel()
        speakerVolumeDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.flushSpeakerVolume()
        }
    }

    func flushSpeakerVolume() {
        speakerVolumeDebounce?.cancel()
        speakerVolumeDebounce = nil
        guard let input = speakerVolumeInput else { return }
        speakerVolumeInput = nil
        enqueue { coordinator in
            await coordinator.setSpeakerVolume(input.basisPoints, bindingGeneration: input.generation)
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
}
