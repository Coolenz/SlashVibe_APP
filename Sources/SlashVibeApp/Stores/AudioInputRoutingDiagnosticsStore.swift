import SlashVibeDeviceProtocols
import Foundation
import SlashVibeDomain

@MainActor
final class AudioInputRoutingDiagnosticsStore: ObservableObject, @unchecked Sendable {
    @Published private(set) var snapshot = AudioInputRoutingSnapshot()

    func ingest(_ snapshot: AudioInputRoutingSnapshot) {
        guard self.snapshot != snapshot else { return }
        self.snapshot = snapshot
    }
}
