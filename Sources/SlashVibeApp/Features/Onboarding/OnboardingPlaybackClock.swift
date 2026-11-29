import Combine
import Foundation
import SlashVibeDeviceProtocols

/// Frame time is presentation state observed by the highlight alone.
/// Updating it must not rebuild the movie representable or its parent artwork.
@MainActor
final class OnboardingPlaybackClock: ObservableObject {
    struct Sample: Equatable {
        var resource = ""
        var seconds: TimeInterval = 0
    }

    @Published private(set) var sample = Sample()

    func update(resource: String, seconds: TimeInterval) {
        let next = Sample(resource: resource, seconds: seconds)
        guard sample != next else { return }
        sample = next
    }
}
