import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

@Suite("VoiceCompletionDecider")
struct VoiceCompletionPipelineTests {
    @Test
    func emptyTextIsIgnoredSilently() async {
        let publisher = MockTranscriptPublisher()
        let pipeline = VoiceCompletionDecider(
            minimumRecordingDuration: .milliseconds(500),
            transcriptPublisher: publisher,
            delivery: .focusedInput
        )

        // Empty text (no final event): ignore, do not submit
        let decision = await pipeline.complete(
            recordingDuration: .seconds(3),
            result: nil
        )

        #expect(decision == .discardEmpty)
        let published = await publisher.snapshot()
        #expect(published.isEmpty)
    }

    @Test(arguments: [
        ("♪", false, VoiceCaptureDelivery.focusedInput),
        ("\u{2026}\u{2026}", false, VoiceCaptureDelivery.focusedInput), // Chinese ellipsis only
        ("\u{3002}", false, VoiceCaptureDelivery.focusedInput), // Chinese full stop only
        ("\u{597D}", true, VoiceCaptureDelivery.focusedInput), // Chinese "good"
        ("OK", true, VoiceCaptureDelivery.focusedInput),
        ("3", true, VoiceCaptureDelivery.focusedInput),
        ("\u{4F60}\u{597D}\u{FF0C}\u{4E16}\u{754C}", true, VoiceCaptureDelivery.focusedInput), // Chinese "hello, world"
        ("original words", true, VoiceCaptureDelivery.screenOther),
    ])
    func onlyLetterOrDigitContentIsDeliverable(
        text: String, deliverable: Bool, delivery: VoiceCaptureDelivery
    ) async {
        let publisher = MockTranscriptPublisher()
        let pipeline = VoiceCompletionDecider(
            minimumRecordingDuration: .milliseconds(500),
            transcriptPublisher: publisher,
            delivery: delivery
        )

        // Short-audio hallucinations are often symbols (Unicode So): text with nothing deliverable is treated as empty, so no symbol is pasted.
        let decision = await pipeline.complete(
            recordingDuration: .seconds(2),
            result: VoiceTranscriptResult(original: text, polished: text)
        )

        if !deliverable {
            #expect(decision == .discardEmpty)
            let published = await publisher.snapshot()
            #expect(published.isEmpty)
        } else if delivery == .screenOther {
            // Screen's Other row only backfills the original text, no paste.
            #expect(decision == .deliverToScreen)
            let published = await publisher.snapshot()
            #expect(published.isEmpty)
        } else {
            #expect(decision == .deliver(text: text, outcome: .pasted))
        }
    }

    /// Delivery: auto-paste the polished text; on paste failure fall back to the clipboard; decision / publishing both reflect the actual destination.
    @Test(arguments: [
        (TranscriptDeliveryOutcome.pasted, "hello world", "\u{4F60}\u{597D}\u{FF0C}\u{4E16}\u{754C}", ["\u{4F60}\u{597D}\u{FF0C}\u{4E16}\u{754C}"]),
        (.copiedToClipboard, "hi", "hi", ["hi"]),
    ] as [(TranscriptDeliveryOutcome, String, String, [String])])
    func validSessionDeliversPolishedTextAndReportsOutcome(
        outcome: TranscriptDeliveryOutcome, original: String, polished: String, published: [String]
    ) async {
        let publisher = MockTranscriptPublisher()
        await publisher.setOutcome(outcome)
        let pipeline = VoiceCompletionDecider(
            minimumRecordingDuration: .milliseconds(500),
            transcriptPublisher: publisher,
            delivery: .focusedInput
        )

        let decision = await pipeline.complete(
            recordingDuration: .seconds(3),
            result: VoiceTranscriptResult(original: original, polished: polished)
        )

        #expect(decision == .deliver(text: polished, outcome: outcome))
        let publishedTexts = await publisher.snapshot()
        #expect(publishedTexts == published)
    }
}
