import Combine
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// The voice state port that the host provides to DisplayCoordinator.
///
/// This is the inversion point of the reverse dependency between Device and Host: `DisplayCoordinator`
/// depends only on this protocol, no longer directly on `VoiceSessionCoordinator`, nor on `VoiceSessionSnapshot`.
@MainActor
public protocol DisplayVoiceStateSource: AnyObject {
    var voiceActivity: DisplayVoiceActivity { get }
    var audioLevelWindow: [AudioLevelSample] { get }
    var voiceActivityPublisher: AnyPublisher<DisplayVoiceActivity, Never> { get }
}
