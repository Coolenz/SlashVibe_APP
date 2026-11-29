import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Maps only Screen-accepted card identities: taskID → voice target from the latest
/// applied publish. A binding survives any number of later publishes while the card
/// stays on the board; a vanished card drops out on the next publish.
@MainActor
final class VoiceTargetResolver {
    private let policy: VoiceRoutingPolicy
    private var targetsByTaskID: [UInt64: VoiceTarget] = [:]

    init(policy: VoiceRoutingPolicy) {
        self.policy = policy
    }

    func record(_ targets: [UInt64: VoiceTarget]) {
        targetsByTaskID = targets
    }

    func resolve(_ input: ScreenInputEvent?, handoff: HostSessionHandoffCoordinator? = nil) -> VoiceTarget {
        // This decision is independent of metadata availability, negotiation,
        // current navigation and host-session handoff state.
        guard policy == .presentedDetail else { return .focusedInput }
        // The device did not attribute this press to a task: ordinary dictation.
        guard let taskID = input?.target?.taskID else { return .focusedInput }
        // Handoff identity is the task, not the original snapshot: reply updates advance its sequence.
        if let target = handoff?.voiceInputTarget(for: taskID) { return target }
        return targetsByTaskID[taskID] ?? .unresolvedDetail
    }

    func reset() {
        targetsByTaskID.removeAll()
    }
}
