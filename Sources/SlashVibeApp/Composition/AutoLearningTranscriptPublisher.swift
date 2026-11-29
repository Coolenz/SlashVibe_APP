import Foundation
import SlashVibeDomain

/// Wrapper around the delivery port: after text is pasted successfully, watch in the background what the user edits in that input field and hand it to the dictionary to learn words (added to the dictionary automatically).
/// Does not change delivery itself: the result is returned as is and observation runs in the background; a new delivery cancels the previous observation that has not finished.
final class AutoLearningTranscriptPublisher: TranscriptPublishPort, @unchecked Sendable {
    private let base: any TranscriptPublishPort
    private let observer: any DictationEditSource
    private let isEnabled: @Sendable () -> Bool
    private let learn: @Sendable (DictationCorrection) async -> Void
    private let lock = NSLock()
    private var observation: Task<Void, Never>?

    init(base: any TranscriptPublishPort, observer: any DictationEditSource,
         isEnabled: @escaping @Sendable () -> Bool, learn: @escaping @Sendable (DictationCorrection) async -> Void) {
        self.base = base
        self.observer = observer
        self.isEnabled = isEnabled
        self.learn = learn
    }

    func publish(_ text: String) async -> TranscriptDeliveryOutcome {
        let outcome = await base.publish(text)
        guard outcome == .pasted, isEnabled() else { return outcome }
        let observer = observer, learn = learn
        let task = Task.detached(priority: .utility) {
            guard let correction = await observer.observeEdits(afterPasting: text), !Task.isCancelled else { return }
            await learn(correction)
        }
        lock.withLock {
            observation?.cancel()
            observation = task
        }
        return outcome
    }
}
