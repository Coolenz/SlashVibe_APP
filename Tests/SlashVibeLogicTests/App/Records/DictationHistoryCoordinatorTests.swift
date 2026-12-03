import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

@Suite("DictationHistoryCoordinator")
@MainActor
struct DictationHistoryCoordinatorTests {

    /// Records freeze the source context: only "delivered and confirmed pasted into the app" writes the source; the other terminal states (delivery cancelled to the clipboard,
    /// too short, empty, failed) likewise carry the frozen source, for history and troubleshooting.
    @Test(arguments: [
        VoiceSessionCompletion.Kind.delivered(
            result: VoiceTranscriptResult(original: "hello", polished: "hello"), outcome: .pasted),
        VoiceSessionCompletion.Kind.delivered(
            result: VoiceTranscriptResult(original: "hello", polished: "hello"), outcome: .copiedToClipboard),
        VoiceSessionCompletion.Kind.discardedTooShort,
        VoiceSessionCompletion.Kind.discardedEmpty,
        VoiceSessionCompletion.Kind.failed(failure: .networkUnavailable),
    ])
    func storedRecordsCarryFrozenSource(_ kind: VoiceSessionCompletion.Kind) async throws {
        let source = DictationSourceContext(bundleIdentifier: "com.tinyspeck.slackmacgap",
            appName: "Slack", scene: .workIm, matchedBy: .bundleId)
        let store = MockDictationRecordStore()
        let coordinator = DictationHistoryCoordinator(store: store)
        let record = try #require(await coordinator.recordSession(VoiceSessionCompletion(
            kind: kind,
            startedAt: Date(), sessionDuration: 3,
            audio: DictationAudioFile(fileName: "a.wav", byteCount: 32044), sourceContext: source)))

        let expectedSource: DictationSourceContext? = {
            if case .delivered(_, .copiedToClipboard) = kind { return nil }
            return source
        }()
        #expect(record.sourceContext == expectedSource)
        if case .delivered = kind {
            #expect(record.status == .delivered)
            #expect(record.rawText == "hello")
            #expect(record.audioFileName == "a.wav")
        }
        let stored = await store.appendedRecords
        #expect(stored == [record])
        #expect(coordinator.snapshot.records == [record])
    }

@Test
    func retentionDeletesOnlyRecordsOlderThanCutoff() async throws {
        let store = MockDictationRecordStore()
        let fresh = makeStoredRecord(text: "New", offset: -3_600)
        let old = makeStoredRecord(text: "Old", offset: -40 * 86_400)
        await store.seed([fresh, old])
        let coordinator = DictationHistoryCoordinator(store: store)
        try await coordinator.load()
        let removed = try await coordinator.deleteRecords(createdBefore: Date().addingTimeInterval(-30 * 86_400))
        #expect(removed == 1)
        #expect(coordinator.snapshot.records.map(\.id) == [fresh.id])
        #expect(try await store.latestRecords().map(\.id) == [fresh.id])
        #expect(try await coordinator.deleteRecords(createdBefore: Date().addingTimeInterval(-30 * 86_400)) == 0)
    }

    // MARK: - Terminal state → record mapping

    @Test
    func deliveredCompletionStoresOriginalAndPolishedWhenDifferent() async throws {
        let store = MockDictationRecordStore()
        let coordinator = DictationHistoryCoordinator(store: store)

        await coordinator.recordSession(
            completion(duration: 4.2, kind: .delivered(
                result: VoiceTranscriptResult(original: "Original", polished: "Polished", polishChanged: true),
                outcome: .pasted
            ), audio: DictationAudioFile(fileName: "a.wav", byteCount: 3_244))
        )

        let appended = await store.appendedRecords
        #expect(appended.count == 1)
        #expect(appended[0].rawText == "Original")
        #expect(appended[0].polishedText == "Polished")
        #expect(appended[0].polishChanged == true)
        #expect(appended[0].audioFileName == "a.wav")
        #expect(appended[0].audioBytes == 3_244)
        #expect(appended[0].duration == 4.2)
        #expect(appended[0].status == .delivered)
        #expect(appended[0].createdAt == Date(timeIntervalSince1970: 100))
    }

    @Test
    func tooShortCompletionStoresLogOnlyRecord() async throws {
        let store = MockDictationRecordStore()
        let coordinator = DictationHistoryCoordinator(store: store)

        await coordinator.recordSession(completion(duration: 0.3, kind: .discardedTooShort))

        let appended = await store.appendedRecords
        #expect(appended.count == 1)
        #expect(appended[0].status == .discardedTooShort)
        #expect(appended[0].rawText.isEmpty)
        #expect(appended[0].audioFileName == nil)
    }

    @Test
    func failedCompletionWithAudioStoresPendingRetryRecord() async throws {
        let store = MockDictationRecordStore()
        let coordinator = DictationHistoryCoordinator(store: store)

        await coordinator.recordSession(
            completion(duration: 2, kind: .failed(failure: .networkUnavailable), audio: DictationAudioFile(fileName: "f.wav", byteCount: 3_244))
        )

        let appended = await store.appendedRecords
        #expect(appended.count == 1)
        #expect(appended[0].status == .failedPendingRetry)
        #expect(appended[0].audioFileName == "f.wav")
        #expect(appended[0].rawText.isEmpty)
    }

    @Test
    func recordSessionPersistsServerSessionIDForDeliveredAndFailed() async throws {
        let store = MockDictationRecordStore()
        let coordinator = DictationHistoryCoordinator(store: store)

        await coordinator.recordSession(
            completion(duration: 1, kind: .delivered(
                result: VoiceTranscriptResult(original: "Original", polished: "Original"),
                outcome: .pasted
            ), serverSessionID: "sess-delivered")
        )
        await coordinator.recordSession(
            completion(duration: 2, kind: .failed(failure: .networkUnavailable), audio: DictationAudioFile(fileName: "f.wav", byteCount: 3_244), serverSessionID: "sess-failed")
        )

        // appendedRecords in insertion order: [delivered, failed]
        let appended = await store.appendedRecords
        #expect(appended.count == 2)
        #expect(appended[0].serverSessionID == "sess-delivered")
        // The failed record likewise carries the sessionId issued by opened, to make the original failure easier to troubleshoot
        #expect(appended[1].serverSessionID == "sess-failed")
    }

    @Test
    func failedCompletionWithoutAudioIsNotRecorded() async throws {
        let store = MockDictationRecordStore()
        let coordinator = DictationHistoryCoordinator(store: store)

        await coordinator.recordSession(
            completion(duration: 1, kind: .failed(failure: .permissionDenied))
        )

        #expect(await store.appendedRecords.isEmpty)
    }

    @Test
    func recognitionInterruptedCompletionStoresPartialTextAndFullAudio() async throws {
        // Recognition interrupted: the first-half text + the complete recording are archived (interrupted marker; state is derivable and retryable); without audio nothing is persisted
        let store = MockDictationRecordStore()
        let coordinator = DictationHistoryCoordinator(store: store)

        await coordinator.recordSession(
            completion(
                duration: 21,
                kind: .recognitionInterrupted(partial: VoiceTranscriptResult(original: "First half", polished: "First half")),
                audio: DictationAudioFile(fileName: "interrupted.wav", byteCount: 44 + 32_000)
            )
        )
        await coordinator.recordSession(
            completion(duration: 1, kind: .recognitionInterrupted(partial: nil))
        )

        let appended = await store.appendedRecords
        #expect(appended.count == 1)
        #expect(appended[0].status == .recognitionInterrupted)
        #expect(appended[0].rawText == "First half")
        #expect(appended[0].interrupted)
        #expect(appended[0].audioFileName == "interrupted.wav")
        #expect(appended[0].hasPlayableAudio)
        #expect(appended[0].duration == 21)
    }

    @Test
    func recordSessionFailureIsSwallowed() async throws {
        let store = MockDictationRecordStore()
        await store.setShouldFail(true)
        let coordinator = DictationHistoryCoordinator(store: store)

        await coordinator.recordSession(
            completion(duration: 1, kind: .delivered(
                result: VoiceTranscriptResult(original: "x", polished: "x"),
                outcome: .pasted
            ))
        )

        #expect(coordinator.snapshot.records.isEmpty)
    }

    @Test
    func recordSessionTrimsSnapshotToLimit() async throws {
        let store = MockDictationRecordStore()
        await store.seed((0..<DictationRecordLimit.maxRecords).map {
            makeStoredRecord(text: "seed-\($0)", offset: TimeInterval(-$0))
        })
        let coordinator = DictationHistoryCoordinator(store: store)
        try await coordinator.load()

        await coordinator.recordSession(
            completion(duration: 2, kind: .delivered(
                result: VoiceTranscriptResult(original: "New record", polished: "New record"),
                outcome: .pasted
            ))
        )

        #expect(coordinator.snapshot.records.count == DictationRecordLimit.maxRecords)
        #expect(coordinator.snapshot.records.first?.rawText == "New record")
    }

    // MARK: - Manual retry

    @Test
    func retrySuccessTransfersRecordInPlaceWithAttemptCount() async throws {
        let store = MockDictationRecordStore()
        let failed = makeStoredRecord(text: "", audioFileName: "f.wav")
        await store.seed([failed])
        let coordinator = DictationHistoryCoordinator(store: store)
        try await coordinator.load()
        coordinator.attachRetryEngine(MockRetryEngine(
            result: VoiceTranscriptResult(original: "Retry original", polished: "Retry polished", polishChanged: true)
        ))

        let updated = try await coordinator.retryRecord(id: failed.id)

        #expect(updated.status == .delivered)
        #expect(updated.rawText == "Retry original")
        #expect(updated.polishedText == "Retry polished")
        #expect(updated.polishChanged == true)
        #expect(updated.attemptCount == 1)
        #expect(updated.id == failed.id)
        #expect(updated.audioFileName == "f.wav")
        // snapshot replaced in place
        #expect(coordinator.snapshot.records[0].status == .delivered)
    }

    @Test
    func retryFailureKeepsPendingAndIncrementsAttemptCount() async throws {
        let store = MockDictationRecordStore()
        let failed = makeStoredRecord(text: "", audioFileName: "f.wav")
        await store.seed([failed])
        let coordinator = DictationHistoryCoordinator(store: store)
        try await coordinator.load()
        coordinator.attachRetryEngine(MockRetryEngine(
            result: nil,
            error: DictationTranscriptionRetryError.speech(.connectionFailed)
        ))

        await #expect(throws: DictationTranscriptionRetryError.speech(.connectionFailed)) {
            try await coordinator.retryRecord(id: failed.id)
        }

        let record = coordinator.snapshot.records[0]
        #expect(record.status == .failedPendingRetry)
        #expect(record.attemptCount == 1)
    }

    @Test
    func retryPromotesInterruptedRecordToDeliveredAndClearsTheMarker() async throws {
        let store = MockDictationRecordStore()
        let interrupted = makeStoredRecord(text: "First half", audioFileName: "interrupted.wav", interrupted: true)
        await store.seed([interrupted])
        let coordinator = DictationHistoryCoordinator(store: store)
        try await coordinator.load()
        coordinator.attachRetryEngine(MockRetryEngine(
            result: VoiceTranscriptResult(original: "First half and the rest", polished: "First half and the rest")
        ))

        #expect(await coordinator.canRetryRecord(interrupted))
        let updated = try await coordinator.retryRecord(id: interrupted.id)

        #expect(updated.status == .delivered)
        #expect(updated.rawText == "First half and the rest")
        #expect(updated.interrupted == false)
        #expect(updated.attemptCount == 1)
        #expect(coordinator.snapshot.records[0].status == .delivered)
    }

    @Test
    func failedRetryKeepsInterruptedRecordInterrupted() async throws {
        let store = MockDictationRecordStore()
        let interrupted = makeStoredRecord(text: "First half", audioFileName: "interrupted.wav", interrupted: true)
        await store.seed([interrupted])
        let coordinator = DictationHistoryCoordinator(store: store)
        try await coordinator.load()
        coordinator.attachRetryEngine(MockRetryEngine(
            result: nil,
            error: DictationTranscriptionRetryError.speech(.connectionFailed)
        ))

        await #expect(throws: DictationTranscriptionRetryError.speech(.connectionFailed)) {
            try await coordinator.retryRecord(id: interrupted.id)
        }

        // The first-half text is kept with its marker: it must not read as a delivered transcription
        let record = coordinator.snapshot.records[0]
        #expect(record.status == .recognitionInterrupted)
        #expect(record.rawText == "First half")
        #expect(record.attemptCount == 1)
    }

    @Test
    func retryWithMissingAudioThrowsAudioMissing() async throws {
        let store = MockDictationRecordStore()
        await store.setForceMissingAudio(true)
        let failed = makeStoredRecord(text: "", audioFileName: "gone.wav")
        await store.seed([failed])
        let coordinator = DictationHistoryCoordinator(store: store)
        try await coordinator.load()
        coordinator.attachRetryEngine(MockRetryEngine(result: VoiceTranscriptResult(original: "x", polished: "x")))

        await #expect(throws: DictationHistoryRetryError.audioMissing) {
            try await coordinator.retryRecord(id: failed.id)
        }
    }
}

// MARK: - Doubles

actor MockDictationRecordStore: DictationRecordStore {
    private(set) var appendedRecords: [DictationRecord] = []
    private var records: [DictationRecord] = []
    private var shouldFail = false
    private var forceMissingAudio = false

    func setShouldFail(_ value: Bool) {
        shouldFail = value
    }

    func setForceMissingAudio(_ value: Bool) {
        forceMissingAudio = value
    }

    func seed(_ seeded: [DictationRecord]) {
        records = seeded.sorted { $0.createdAt > $1.createdAt }
    }

    func append(_ record: DictationRecord) async throws {
        if shouldFail { throw DictationRecordError.persistenceFailed }
        appendedRecords.append(record)
        records.insert(record, at: 0)
    }

    func latestRecords() async throws -> [DictationRecord] {
        if shouldFail { throw DictationRecordError.persistenceFailed }
        return records
    }

    func deleteRecord(id: UUID) async throws {
        if shouldFail { throw DictationRecordError.persistenceFailed }
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw DictationRecordError.recordNotFound
        }
        records.remove(at: index)
    }

    func deleteAllRecords() async throws {
        if shouldFail { throw DictationRecordError.persistenceFailed }
        records.removeAll()
    }

    func audioFileURL(forFileName fileName: String) async -> URL? {
        forceMissingAudio ? nil : URL(fileURLWithPath: "/tmp/" + fileName)
    }

    func updateRecord(
        id: UUID,
        rawText: String,
        polishedText: String?,
        attemptCount: Int,
        polishChanged: Bool?,
        polishStatus: VoicePolishStatus?,
        serverSessionID: String?,
        variant: String?,
        secondPass: String?,
        interrupted: Bool = false
    ) async throws -> DictationRecord {
        if shouldFail { throw DictationRecordError.persistenceFailed }
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw DictationRecordError.recordNotFound
        }
        let current = records[index]
        let updated = DictationRecord(
            id: id,
            createdAt: current.createdAt,
            duration: current.duration,
            rawText: rawText,
            polishedText: polishedText,
            audioFileName: current.audioFileName,
            attemptCount: attemptCount,
            polishChanged: polishChanged,
            polishStatus: polishStatus,
            serverSessionID: serverSessionID,
            interrupted: interrupted,
            variant: variant,
            secondPass: secondPass,
            sourceContext: current.sourceContext
        )
        records[index] = updated
        return updated
    }

    func loadAudioPCM(for record: DictationRecord) async -> DictationAudioPCM? {
        if forceMissingAudio { return nil }
        guard record.audioFileName != nil else { return nil }
        return DictationAudioPCM(data: Data(repeating: 0, count: 16), sampleRate: 16_000)
    }
}

private final class MockRetryEngine: DictationTranscriptionRetrier, @unchecked Sendable {
    private let result: VoiceTranscriptResult?
    private let error: Error?

    init(result: VoiceTranscriptResult?, error: Error? = nil) {
        self.result = result
        self.error = error
    }

    func transcribe(pcm: Data, sampleRate: Int) async throws -> VoiceTranscriptResult {
        if let error { throw error }
        guard let result else { throw DictationTranscriptionRetryError.emptyTranscript }
        return result
    }
}

// MARK: - Record duration basis

// MARK: - Helpers

private func completion(
    duration: TimeInterval,
    kind: VoiceSessionCompletion.Kind,
    audio: DictationAudioFile? = nil,
    audioDuration: TimeInterval? = nil,
    recordingDuration: TimeInterval? = nil,
    serverSessionID: String? = nil
) -> VoiceSessionCompletion {
    VoiceSessionCompletion(
        kind: kind,
        startedAt: Date(timeIntervalSince1970: 100),
        sessionDuration: duration,
        recordingDuration: recordingDuration,
        audio: audio,
        audioDuration: audioDuration,
        serverSessionID: serverSessionID
    )
}

private func makeStoredRecord(text: String, offset: TimeInterval = 0, audioFileName: String? = nil, serverSessionID: String? = nil, interrupted: Bool = false) -> DictationRecord {
    DictationRecord(
        id: UUID(),
        createdAt: Date().addingTimeInterval(offset),
        duration: 1.5,
        rawText: text,
        polishedText: nil,
        audioFileName: audioFileName,
        serverSessionID: serverSessionID,
        interrupted: interrupted
    )
}
