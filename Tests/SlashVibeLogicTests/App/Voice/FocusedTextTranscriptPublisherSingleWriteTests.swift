import AppKit
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

@Suite(.serialized)
struct FocusedTextTranscriptPublisherSingleWriteTests {
    @Test @MainActor
    func clipboardFailureDoesNotPasteOrReportSuccess() async {
        let paste = RecordingPastePerformer(result: true)
        let publisher = FocusedTextTranscriptPublisher(
            applicationTracker: FrontmostApplicationTracker(), accessibilityTrustOverride: true,
            pastePerformer: paste.handler, clipboardWriter: { _ in false }
        )
        #expect(await publisher.publish("retained transcript") == .clipboardWriteFailed)
        #expect(paste.callCount == 0)
    }

    @Test
    @MainActor
    func pasteFailureReturnsCopiedToClipboardWithoutRetryingInsertion() async throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let paste = RecordingPastePerformer(result: false)
        let publisher = FocusedTextTranscriptPublisher(
            applicationTracker: FrontmostApplicationTracker(),
            accessibilityTrustOverride: true,
            pastePerformer: paste.handler
        )

        let outcome = await publisher.publish("once-only")

        #expect(outcome == .copiedToClipboard)
        #expect(paste.callCount == 1)
        #expect(paste.received == ["once-only"])
        // Paste-failure fallback: the transcript stays on the clipboard for manual Cmd+V; under the default policy it carries the transient marker and does not enter history.
        #expect(pasteboard.string(forType: .string) == "once-only")
        #expect(pasteboard.types?.contains(FocusedTextTranscriptPublisher.transientPasteboardType) == true)
        _ = publisher
    }

    /// Trial dictation (onboarding preview) suppression: the paste channel is not called, nominal pasted is returned, the transcript only enters history.
    @Test
    @MainActor
    func deliverySuppressedSkipsPastePathEntirely() async throws {
        let paste = RecordingPastePerformer(result: true)
        let publisher = FocusedTextTranscriptPublisher(
            applicationTracker: FrontmostApplicationTracker(),
            accessibilityTrustOverride: true,
            pastePerformer: paste.handler
        )
        publisher.setDeliverySuppressed(true)

        let outcome = await publisher.publish("trial-transcript")

        #expect(outcome == .pasted)
        #expect(paste.callCount == 0)
        publisher.setDeliverySuppressed(false)
    }

    /// Default clipboard policy: after confirming the target has consumed it, restore the clipboard content from before the paste;
    /// both the transcript write and the restore write carry the transient marker.
    @Test
    @MainActor
    func confirmedPasteRestoresPreviousClipboardByDefault() async throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("original-clipboard", forType: .string)
        let paste = RecordingPastePerformer(result: true)
        let publisher = FocusedTextTranscriptPublisher(
            applicationTracker: FrontmostApplicationTracker(),
            accessibilityTrustOverride: true,
            pastePerformer: paste.handler,
            pasteConsumptionConfirmationOverride: true
        )

        let outcome = await publisher.publish("transcript")

        #expect(outcome == .pasted)
        #expect(paste.callCount == 1)
        // The transcript write carries the transient marker: clipboard history tools do not record the transcript.
        #expect(paste.pasteboardTypesAtCall.first?.contains(FocusedTextTranscriptPublisher.transientPasteboardType.rawValue) == true)
        // After the paste, the original content is restored, and the restore write also carries the transient marker (the old content's timestamp/ordering is not refreshed).
        #expect(pasteboard.string(forType: .string) == "original-clipboard")
        #expect(pasteboard.types?.contains(FocusedTextTranscriptPublisher.transientPasteboardType) == true)
    }

    /// Cmd+V only means the event has been delivered; when it cannot be confirmed that the target consumed it, the old clipboard must not be restored,
    /// otherwise an App that handles the event late would paste the old content. The delivery result is still pasted: targets whose AX value cannot be read
    /// (browser web inputs, Electron, terminals) must not prompt the user to paste manually because of this.
    @Test(arguments: [false, true])
    @MainActor
    func unconfirmedPasteReportsPastedAndLeavesTranscriptOnClipboard(keepsHistory: Bool) async throws {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("original-clipboard", forType: .string)
        let paste = RecordingPastePerformer(result: true)
        let publisher = FocusedTextTranscriptPublisher(
            applicationTracker: FrontmostApplicationTracker(),
            accessibilityTrustOverride: true,
            pastePerformer: paste.handler,
            pasteConsumptionConfirmationOverride: false,
            keepsTranscriptInClipboardHistory: { keepsHistory }
        )

        let outcome = await publisher.publish("transcript")

        #expect(outcome == .pasted)
        #expect(paste.callCount == 1)
        #expect(pasteboard.string(forType: .string) == "transcript")
        #expect((pasteboard.types?.contains(FocusedTextTranscriptPublisher.transientPasteboardType) == true) == !keepsHistory)
    }

    /// Consumption verdict: any single AX read failure (nil) must not be treated as a value change — a transient failure of a busy target,
    /// if counted as consumption, would restore the old content before the target reads the clipboard and paste the old text out.
    @Test
    func pasteConsumptionRequiresSuccessfulReadsOnBothSides() {
        #expect(FocusedTextTranscriptPublisher.isPasteConsumed(before: "", current: nil, transcript: "transcript") == false)
        #expect(FocusedTextTranscriptPublisher.isPasteConsumed(before: nil, current: "transcript", transcript: "transcript") == false)
        #expect(FocusedTextTranscriptPublisher.isPasteConsumed(before: nil, current: nil, transcript: "transcript") == false)
    }

}

@MainActor
private final class RecordingPastePerformer {
    private let box: PastePerformerBox
    let handler: @Sendable (_ text: String, _ processIdentifier: pid_t?) async -> Bool

    var callCount: Int { box.callCount }
    var received: [String] { box.received }
    /// The type on the clipboard (rawValue) at each paste call, used to assert when the transient marker is written.
    var pasteboardTypesAtCall: [[String]] { box.pasteboardTypes }

    init(result: Bool) {
        let box = PastePerformerBox()
        self.box = box
        self.handler = { text, _ in
            let types = await MainActor.run {
                NSPasteboard.general.types?.map(\.rawValue) ?? []
            }
            box.record(text: text, pasteboardTypes: types)
            return result
        }
    }
}

private final class PastePerformerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedReceived: [String] = []
    private var storedCallCount = 0
    private var storedPasteboardTypes: [[String]] = []

    func record(text: String, pasteboardTypes: [String]) {
        lock.lock()
        storedCallCount += 1
        storedReceived.append(text)
        storedPasteboardTypes.append(pasteboardTypes)
        lock.unlock()
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCallCount
    }

    var received: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storedReceived
    }

    var pasteboardTypes: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return storedPasteboardTypes
    }
}
