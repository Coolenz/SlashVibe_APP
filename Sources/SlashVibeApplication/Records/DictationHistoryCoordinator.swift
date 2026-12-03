import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Application-layer entry for recording terminal states of a dictation session.
/// VoiceSessionCoordinator hands all terminal states to this protocol; the implementation decides which are recorded and in what status (docs/modules/VoiceInput/voice-session-state.md "failure retrieval seam").
/// Returns the newly created DictationRecord (a terminal state whose append succeeded); terminal states that are not recorded (cancelled /
/// discardedEmpty for headless-shell audio, append failure) return nil.
public protocol DictationSessionRecorder: Sendable {
    @discardableResult
    func recordSession(_ completion: VoiceSessionCompletion) async -> DictationRecord?
    func canRetryRecord(_ record: DictationRecord) async -> Bool
    func hasSavedRecording(_ record: DictationRecord) async -> Bool
}

/// Manual retry engine for failed records (one-shot transcription).
public protocol DictationTranscriptionRetrier: Sendable {
    func transcribe(pcm: Data, sampleRate: Int) async throws -> VoiceTranscriptResult
}

/// Precondition failure for manual retry.
public enum DictationHistoryRetryError: Error, Sendable, Equatable {
    case recordNotFound
    case notPendingRetry
    case retryEngineUnavailable
    case audioMissing
}

/// Application-layer source-of-truth owner for local dictation records.
/// The UI only issues commands; this class handles store calls + one consolidated snapshot publish.
@MainActor
public final class DictationHistoryCoordinator: ObservableObject {
    public struct Snapshot: Equatable, Sendable {
        public let records: [DictationRecord]
        public let isLoading: Bool

        public static let empty = Snapshot(records: [], isLoading: false)
    }

    @Published public private(set) var snapshot: Snapshot = .empty

    private let store: any DictationRecordStore
    private let logHandler: @Sendable (String) -> Void
    // Injected after the composition root: the retry engine depends on SpeechComposition's starter/caps (built after records in build order)
    private var retryEngine: (any DictationTranscriptionRetrier)?

    public init(
        store: any DictationRecordStore,
        logHandler: (@Sendable (String) -> Void)? = nil
    ) {
        self.store = store
        self.logHandler = logHandler ?? { _ in }
    }

    public func attachRetryEngine(_ engine: any DictationTranscriptionRetrier) {
        retryEngine = engine
    }

    public func load() async throws {
        snapshot = Snapshot(records: snapshot.records, isLoading: true)
        do {
            let records = try await store.latestRecords()
            snapshot = Snapshot(records: records, isLoading: false)
        } catch {
            snapshot = Snapshot(records: snapshot.records, isLoading: false)
            throw error
        }
    }

    public func deleteRecord(id: UUID) async throws {
        try await store.deleteRecord(id: id)
        snapshot = Snapshot(
            records: snapshot.records.filter { $0.id != id },
            isLoading: snapshot.isLoading
        )
    }

    public func deleteAllRecords() async throws {
        try await store.deleteAllRecords()
        snapshot = Snapshot(records: [], isLoading: snapshot.isLoading)
    }

    /// Retention period: deletes records whose start time is earlier than `cutoff` (together with their audio), then commits a snapshot once. Returns the number of records deleted.
    @discardableResult
    public func deleteRecords(createdBefore cutoff: Date) async throws -> Int {
        let expired = try await store.latestRecords().filter { $0.createdAt < cutoff }
        guard !expired.isEmpty else { return 0 }
        for record in expired {
            try await store.deleteRecord(id: record.id)
        }
        let removed = Set(expired.map(\.id))
        snapshot = Snapshot(records: snapshot.records.filter { !removed.contains($0.id) }, isLoading: snapshot.isLoading)
        return expired.count
    }

    public func audioFileURL(for record: DictationRecord) async -> URL? {
        guard let fileName = record.audioFileName else { return nil }
        return await store.audioFileURL(forFileName: fileName)
    }

    // MARK: - terminal state -> record mapping

    /// Success: text + audio; too short: trace only; failure: audio pending; no speech detected: head-shell audio is stored as "recording empty".
    /// Terminal states that are cancelled / whose audio was not written to disk are not recorded (transparency is carried by the overlay's immediate prompt).
    /// Returns the newly created record (a terminal state whose append succeeded); returns nil if not recorded or the append failed.
    @discardableResult
    public func recordSession(_ completion: VoiceSessionCompletion) async -> DictationRecord? {
        let record: DictationRecord
        switch completion.kind {
        case .delivered(let result, let outcome):
            // Only store polished text separately when polishChanged == true (with no change / fallback, the delivered text is the original, and the read side shows a single column)
            let polishedText = result.polishChanged == true ? result.polished : nil
            record = DictationRecord(
                id: UUID(),
                createdAt: completion.startedAt,
                duration: completion.recordDuration,
                rawText: result.original,
                polishedText: polishedText,
                audioFileName: completion.audio?.fileName,
                audioBytes: completion.audio?.byteCount,
                polishChanged: result.polishChanged,
                polishStatus: result.polishStatus,
                serverSessionID: completion.serverSessionID,
                variant: completion.variant,
                secondPass: completion.secondPass,
                // Clipboard delivery has no actual receiving app, so the frontmost app at capture time is not recorded as the source.
                sourceContext: outcome == .copiedToClipboard ? nil : completion.sourceContext
            )
        case .discardedTooShort:
            record = DictationRecord(
                id: UUID(),
                createdAt: completion.startedAt,
                duration: completion.recordDuration,
                rawText: "",
                polishedText: nil,
                audioFileName: nil,
                serverSessionID: completion.serverSessionID,
                variant: completion.variant,
                secondPass: nil,
                sourceContext: completion.sourceContext
            )
        case .failed(let failure):
            guard let audio = completion.audio else { return nil }
            record = DictationRecord(
                id: UUID(),
                createdAt: completion.startedAt,
                duration: completion.recordDuration,
                rawText: "",
                polishedText: nil,
                audioFileName: audio.fileName,
                audioBytes: audio.byteCount,
                serverSessionID: completion.serverSessionID,
                noSpeech: failure.isNoSpeechVerdict,
                variant: completion.variant,
                secondPass: completion.secondPass,
                sourceContext: completion.sourceContext
            )
        case .recognitionInterrupted(let partial):
            // Recognition interrupted: the first-half final text + the full recording are archived (interrupted flag, status derived from content
            // as recognitionInterrupted, retryable); with no audio (side channel not enabled / write failed) no record is stored
            guard let audio = completion.audio else { return nil }
            record = DictationRecord(
                id: UUID(),
                createdAt: completion.startedAt,
                duration: completion.recordDuration,
                rawText: partial?.original ?? "",
                polishedText: nil,
                audioFileName: audio.fileName,
                audioBytes: audio.byteCount,
                serverSessionID: completion.serverSessionID,
                interrupted: true,
                variant: completion.variant,
                secondPass: completion.secondPass,
                sourceContext: completion.sourceContext
            )
        case .discardedEmpty:
            // No speech detected: the full audio is stored as a "recording empty" record (replayable for checking, no retry); with no audio (side channel not enabled / write failed) not stored
            guard let audio = completion.audio else { return nil }
            record = DictationRecord(
                id: UUID(),
                createdAt: completion.startedAt,
                duration: completion.recordDuration,
                rawText: "",
                polishedText: nil,
                audioFileName: audio.fileName,
                audioBytes: audio.byteCount,
                serverSessionID: completion.serverSessionID,
                noSpeech: true,
                variant: completion.variant,
                secondPass: completion.secondPass,
                sourceContext: completion.sourceContext
            )
        case .cancelled:
            return nil
        case .deliveredToScreen:
            // The Screen's Other round only backfills the device and does not enter local dictation records.
            return nil
        }

        do {
            try await store.append(record)
        } catch {
            // A record is a side-channel product of dictation: a store failure is only traced and does not affect the main dictation path
            logHandler("dictation record append failed: \(error)")
            return nil
        }
        // Incremental snapshot merge: while the page is on screen the UI subscribes to objectWillChange to consume it (an empty list must also be shown,
        // the first record cannot wait for re-entering the page); with no subscriber, publish has no side effects
        var records = [record] + snapshot.records
        if records.count > DictationRecordLimit.maxRecords {
            records = Array(records.prefix(DictationRecordLimit.maxRecords))
        }
        snapshot = Snapshot(records: records, isLoading: snapshot.isLoading)
        return record
    }

    // MARK: - Manual retry

    public func hasSavedRecording(_ record: DictationRecord) async -> Bool {
        guard record.hasPlayableAudio, let fileName = record.audioFileName,
              snapshot.records.contains(where: { $0.id == record.id }) else { return false }
        return await store.audioFileURL(forFileName: fileName) != nil
    }

    /// States a manual retry accepts. A recognition-interrupted record keeps the full recording, so it retries like a failed one:
    /// a successful retry delivers it and a failed one leaves it interrupted (the marker is kept, see `updateRecord`).
    private static let retryableStatuses: Set<DictationRecordStatus> = [.failedPendingRetry, .recognitionInterrupted]

    public func canRetryRecord(_ record: DictationRecord) async -> Bool {
        guard retryEngine != nil, Self.retryableStatuses.contains(record.status) else { return false }
        return await hasSavedRecording(record)
    }

    /// In-place transition: success -> the record is promoted to delivered (text enters the list, audio is kept, the interrupt marker is cleared);
    /// still failing -> the record keeps its state (failed-pending or recognition-interrupted), attempt count + 1.
    /// The delivery action on success (copy to clipboard) is performed by the UI layer.
    @discardableResult
    public func retryRecord(id: UUID) async throws -> DictationRecord {
        guard let index = snapshot.records.firstIndex(where: { $0.id == id }) else {
            throw DictationHistoryRetryError.recordNotFound
        }
        let record = snapshot.records[index]
        guard Self.retryableStatuses.contains(record.status) else {
            throw DictationHistoryRetryError.notPendingRetry
        }
        guard let retryEngine else {
            throw DictationHistoryRetryError.retryEngineUnavailable
        }
        guard let pcm = await store.loadAudioPCM(for: record) else {
            throw DictationHistoryRetryError.audioMissing
        }

        do {
            let result = try await retryEngine.transcribe(pcm: pcm.data, sampleRate: pcm.sampleRate)
            let polishedText = result.polishChanged == true ? result.polished : nil
            let updated = try await store.updateRecord(
                id: id,
                rawText: result.original,
                polishedText: polishedText,
                attemptCount: record.attemptCount + 1,
                polishChanged: result.polishChanged,
                polishStatus: result.polishStatus,
                serverSessionID: result.serverSessionID,
                variant: result.variant ?? record.variant,
                secondPass: result.secondPass,
                interrupted: false
            )
            replaceSnapshotRecord(updated)
            return updated
        } catch {
            // Still failing: stay pending and accumulate the attempt count; a failure of the accumulation itself is only traced and does not mask the original error.
            // serverSessionID keeps its original value (the retry produced no new text, and the record still points to the server session that produced the current text).
            if let updated = try? await store.updateRecord(
                id: id,
                rawText: record.rawText,
                polishedText: record.polishedText,
                attemptCount: record.attemptCount + 1,
                polishChanged: record.polishChanged,
                polishStatus: record.polishStatus,
                serverSessionID: record.serverSessionID,
                variant: record.variant,
                secondPass: record.secondPass,
                interrupted: record.interrupted
            ) {
                replaceSnapshotRecord(updated)
            } else {
                logHandler("dictation record retry-attempt accounting failed: \(error)")
            }
            throw error
        }
    }

    // MARK: - Internal

    private func replaceSnapshotRecord(_ updated: DictationRecord) {
        guard let index = snapshot.records.firstIndex(where: { $0.id == updated.id }) else { return }
        var records = snapshot.records
        records[index] = updated
        snapshot = Snapshot(records: records, isLoading: snapshot.isLoading)
    }
}

extension DictationHistoryCoordinator: DictationSessionRecorder {}
