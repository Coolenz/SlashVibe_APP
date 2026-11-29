import Combine
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

// MARK: - Existing Host-side types directly satisfy the Device ports
//
// These conformances belong to Host/Application, not Device/Application.
// If Device is later split into a separate module, this file can stay on the Host side and be changed to import the Device module.

extension VoiceSessionCoordinator: DisplayVoiceStateSource {
    public var voiceActivity: DisplayVoiceActivity {
        Self.displayVoiceActivity(from: snapshot.state)
    }

    public var voiceActivityPublisher: AnyPublisher<DisplayVoiceActivity, Never> {
        $snapshot
            .map(\.state)
            .map(Self.displayVoiceActivity(from:))
            .eraseToAnyPublisher()
    }

    private static func displayVoiceActivity(
        from state: VoiceSessionState
    ) -> DisplayVoiceActivity {
        switch state {
        case .idle: .idle
        case .preparing: .preparing
        case .connecting: .connecting
        case .recording: .recording
        case .finalizing: .finalizing
        case .failed: .failed
        }
    }
}
