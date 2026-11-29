import Combine
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

@MainActor
final class RecordingStore: ObservableObject {
    private let coordinator: VoiceSessionCoordinator
    private let pushToTalkSource: OnScreenPushToTalkSource
    private let isOnboardingCompleted: () -> Bool
    private var cancellables = Set<AnyCancellable>()

    init(
        coordinator: VoiceSessionCoordinator,
        pushToTalkSource: OnScreenPushToTalkSource,
        isOnboardingCompleted: @escaping () -> Bool = { true }
    ) {
        self.coordinator = coordinator
        self.pushToTalkSource = pushToTalkSource
        self.isOnboardingCompleted = isOnboardingCompleted

        coordinator.$snapshot
            .map(\.state)
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    var usageDidPersistPublisher: AnyPublisher<Void, Never> {
        coordinator.usageDidPersistPublisher
    }

    var isRecordingFlowActive: Bool {
        switch coordinator.snapshot.state {
        case .preparing, .connecting, .recording:
            return true
        case .idle, .finalizing, .failed:
            return false
        }
    }

    var failureMessage: UserFacingMessage? { coordinator.snapshot.userMessage }

    var isBusyWithoutStopAction: Bool {
        coordinator.snapshot.state == .finalizing
    }

    var isActionDisabled: Bool {
        !isOnboardingCompleted() || isBusyWithoutStopAction
    }

    func beginRecording() {
        guard isOnboardingCompleted() else { return }
        guard !isRecordingFlowActive, !isBusyWithoutStopAction else { return }
        pushToTalkSource.sendPressed()
    }

    func endRecording() {
        pushToTalkSource.sendReleased()
    }
}
