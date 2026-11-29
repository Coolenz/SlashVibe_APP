import Foundation
import SlashVibeDomain

/// closed delivery decision (capture-settlement.md "Settlement rules"): recording duration < 500ms discarded →
/// no deliverable text discarded → paste per delivery destination or return to the Other row of the Screen.
/// polish is embedded in the WS session (`polishDone`); this type only decides "whether to deliver and how".
struct VoiceCompletionDecider {
    let minimumRecordingDuration: Duration   // very-short discard threshold (500ms)
    let transcriptPublisher: any TranscriptPublishPort
    let delivery: VoiceCaptureDelivery

    enum Decision: Equatable {
        case discardTooShort   // < 500ms: discard the whole segment, do not deliver
        case discardEmpty      // no deliverable text: do not publish; the runner prompts to check the microphone and records "recording empty"
        case deliver(text: String, outcome: TranscriptDeliveryOutcome)  // auto paste
        case deliverToScreen   // fill back to the Other row: no paste, fill back the original text
    }

    func complete(
        recordingDuration: Duration,
        result: VoiceTranscriptResult?
    ) async -> Decision {
        guard recordingDuration >= minimumRecordingDuration else {
            return .discardTooShort
        }
        guard let result,
              containsDeliverableContent(result.original)
        else {
            return .discardEmpty
        }
        switch delivery {
        case .focusedInput:
            let outcome = await transcriptPublisher.publish(result.polished)
            return .deliver(text: result.polished, outcome: outcome)
        case .screenOther:
            return .deliverToScreen
        }
    }
}

/// Deliverable text: contains at least one letter or digit (Han characters, kana, Latin letters and digits all count as letters/digits).
/// On short audio ASR may label noise with symbols like `♪` (Unicode So); pasting that would produce a dictation with no content,
/// so it is handled the same as "no speech detected".
private func containsDeliverableContent(_ text: String) -> Bool {
    text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
}
