import AppKit
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

enum RecordsToastKind: Equatable {
    case cleared
    case deleted
    case deleteFailed
    case clearFailed
    case retrySucceeded
    case retryFailed
    case copied
    case audioUnavailable
    case exported
    case exportFailed
    case routeRecordMissing
}

struct RecordsToastState: Identifiable, Equatable {
    let id: UUID
    let kind: RecordsToastKind
}

/// Playback state of a single record (only one on the page plays at a time).
struct RecordPlaybackUIState: Equatable {
    let recordID: UUID
    let isPlaying: Bool
    let currentTime: TimeInterval
    let duration: TimeInterval
}

/// Waveform peaks of the current inline player (already normalized by the global maximum amplitude).
struct RecordWaveform: Equatable {
    let recordID: UUID
    let peaks: [Float]
    var isUnavailable = false
}

struct RecordsPageUIState: Equatable {
    var records: [DictationRecord] = []
    /// Ids of records whose audio file still exists and can be played back.
    var playableRecordIDs: Set<UUID> = []
    var isLoading = false
    /// Id of the record being manually retried (at most one at a time).
    var retryingRecordID: UUID?
    var toast: RecordsToastState?
    /// Records cannot be read: the page's empty state says "could not be read", so an empty list does not pass as "none at all".
    var loadFailed = false

    static let initial = RecordsPageUIState()
}

@MainActor
final class RecordsPageModel: ObservableObject {
    /// Number of waveform bars of the inline player (shared by reading and rendering, see `RecordsWaveformMetrics`).
    static let waveformBarCount = RecordsWaveformMetrics.barCount

    @Published private(set) var uiState = RecordsPageUIState.initial
    @Published private(set) var playback: RecordPlaybackUIState?
    @Published private(set) var waveforms: [UUID: RecordWaveform] = [:]

    private let coordinator: DictationHistoryCoordinator
    private let audioPlayer: any DictationAudioPlaybackPort
    private let waveformReader: any DictationAudioWaveformSource
    private var pollTask: Task<Void, Never>?
    private var playbackRequestID = UUID()
    private var unavailableAudioRecordIDs: Set<UUID> = []
    private var loadingWaveforms: Set<UUID> = []

    init(
        coordinator: DictationHistoryCoordinator,
        audioPlayer: any DictationAudioPlaybackPort,
        waveformReader: any DictationAudioWaveformSource
    ) {
        self.coordinator = coordinator
        self.audioPlayer = audioPlayer
        self.waveformReader = waveformReader
    }

    func load() async {
        uiState.isLoading = true
        do {
            try await coordinator.load()
            uiState.loadFailed = false
            await syncFromSnapshot()
        } catch {
            uiState.isLoading = false
            uiState.loadFailed = true
        }
    }

    /// Commit uiState once from the coordinator snapshot. Trigger points: after a page action completes,
    /// and objectWillChange while the page is on screen (a new dictation lands a record, including the empty-list case for the first one).
    /// Only verifies the playability of the audio of newly appearing records; existing conclusions are reused.
    func syncFromSnapshot() async {
        var state = uiState
        state.records = coordinator.snapshot.records
        let recordIDs = Set(state.records.map(\.id))
        state.playableRecordIDs.formIntersection(recordIDs)
        unavailableAudioRecordIDs.formIntersection(recordIDs)
        for record in state.records
        where record.hasPlayableAudio
            && !state.playableRecordIDs.contains(record.id)
            && !unavailableAudioRecordIDs.contains(record.id) {
            if await coordinator.audioFileURL(for: record) != nil {
                state.playableRecordIDs.insert(record.id)
            } else {
                unavailableAudioRecordIDs.insert(record.id)
            }
        }
        state.playableRecordIDs.subtract(unavailableAudioRecordIDs)
        state.isLoading = false
        uiState = state
    }

    @discardableResult
    func deleteRecord(id: UUID) async -> Bool {
        if playback?.recordID == id {
            stopPlayback()
        }
        do {
            try await coordinator.deleteRecord(id: id)
            await syncFromSnapshot()
            presentToast(.deleted)
            return true
        } catch {
            presentToast(.deleteFailed)
            return false
        }
    }

    /// Delete expired records according to "Settings › General › Transcription record retention"; 0 = keep forever, delete nothing.
    func applyRetention(days: Int, now: Date = Date()) async {
        guard days > 0 else { return }
        do {
            let removed = try await coordinator.deleteRecords(createdBefore: now.addingTimeInterval(-Double(days) * 86_400))
            if removed > 0 { await syncFromSnapshot() }
        } catch {
            SlashVibeLog.log("record retention cleanup failed: \(error)", category: .voice, level: .warning)
        }
    }

    @discardableResult
    func clearAllRecords() async -> Bool {
        stopPlayback()
        do {
            try await coordinator.deleteAllRecords()
            await syncFromSnapshot()
            presentToast(.cleared)
            return true
        } catch {
            presentToast(.clearFailed)
            return false
        }
    }

    // MARK: - Manual retry

    func retryRecord(_ record: DictationRecord) async {
        guard uiState.retryingRecordID == nil else { return }
        uiState.retryingRecordID = record.id
        defer { uiState.retryingRecordID = nil }

        do {
            let updated = try await coordinator.retryRecord(id: record.id)
            await syncFromSnapshot()
            copyToClipboard(updated.polishedText ?? updated.rawText)
            presentToast(.retrySucceeded)
        } catch {
            // The attempt count may already be +1 on the failure side; refresh from the coordinator snapshot
            await syncFromSnapshot()
            presentToast(.retryFailed)
        }
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The export panel is a presentation effect; the history coordinator remains the audio owner.
    func exportAudio(for record: DictationRecord) async {
        guard let source = await coordinator.audioFileURL(for: record) else { presentToast(.audioUnavailable); return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.lastPathComponent
        guard await panel.begin() == .OK, let destination = panel.url else { return }
        guard destination.standardizedFileURL != source.standardizedFileURL else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.copyItem(at: source, to: destination)
            presentToast(.exported)
        } catch { presentToast(.exportFailed) }
    }

    // MARK: - Copy

    /// Explicit copy button: writes to the clipboard + toast feedback (the same copy semantics as a successful retry delivery).
    func copyText(_ text: String) {
        copyToClipboard(text)
        presentToast(.copied)
    }

    // MARK: - Playback

    func togglePlayback(for record: DictationRecord) async {
        let requestID = beginPlaybackRequest()
        guard let url = await coordinator.audioFileURL(for: record) else {
            guard playbackRequestID == requestID else { return }
            markAudioUnavailable(recordID: record.id)
            return
        }
        guard playbackRequestID == requestID else { return }
        if let state = audioPlayer.togglePlayback(url: url) {
            unavailableAudioRecordIDs.remove(record.id)
            uiState.playableRecordIDs.insert(record.id)
            commitPlayback(state, recordID: record.id)
        } else {
            markAudioUnavailable(recordID: record.id)
        }
    }

    func seekPlayback(for record: DictationRecord, to time: TimeInterval) async {
        if let playback,
           playback.recordID == record.id,
           playback.duration > 0,
           time >= playback.duration - 0.05 {
            stopPlayback()
            return
        }
        let requestID = beginPlaybackRequest()
        guard let url = await coordinator.audioFileURL(for: record) else {
            guard playbackRequestID == requestID else { return }
            markAudioUnavailable(recordID: record.id)
            return
        }
        guard playbackRequestID == requestID else { return }
        guard let state = audioPlayer.seekPlayback(url: url, to: time) else {
            markAudioUnavailable(recordID: record.id)
            return
        }
        unavailableAudioRecordIDs.remove(record.id)
        uiState.playableRecordIDs.insert(record.id)
        commitPlayback(state, recordID: record.id)
    }

    func stopPlayback() {
        playbackRequestID = UUID()
        audioPlayer.stopPlayback()
        playback = nil
        pollTask?.cancel()
        pollTask = nil
    }

    /// Real peaks are read as soon as the audio is expanded; each record is cached independently, so switching playback does not mix up waveforms.
    func loadWaveform(for recordID: UUID) async {
        guard waveforms[recordID]?.isUnavailable != false,
              loadingWaveforms.insert(recordID).inserted else { return }
        defer { loadingWaveforms.remove(recordID) }
        guard
            let record = uiState.records.first(where: { $0.id == recordID }),
            let url = await coordinator.audioFileURL(for: record)
        else {
            waveforms[recordID] = RecordWaveform(recordID: recordID, peaks: [], isUnavailable: true)
            return
        }
        let reader = waveformReader
        let barCount = Self.waveformBarCount
        do {
            let peaks = try await Task.detached(priority: .utility) {
                try reader.peaks(url: url, barCount: barCount)
            }.value
            waveforms[recordID] = RecordWaveform(recordID: recordID, peaks: peaks, isUnavailable: peaks.isEmpty)
        } catch {
            waveforms[recordID] = RecordWaveform(recordID: recordID, peaks: [], isUnavailable: true)
        }
    }

    func dismissToast(id: UUID) {
        guard uiState.toast?.id == id else { return }
        uiState.toast = nil
    }

    // MARK: - Internal

    private func beginPlaybackRequest() -> UUID {
        let requestID = UUID()
        playbackRequestID = requestID
        return requestID
    }

    private func markAudioUnavailable(recordID: UUID) {
        unavailableAudioRecordIDs.insert(recordID)
        uiState.playableRecordIDs.remove(recordID)
        stopPlayback()
        presentToast(.audioUnavailable)
    }

    private func startPlaybackPolling() {
        pollTask?.cancel()
        guard playback?.isPlaying == true else {
            pollTask = nil
            return
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                self.refreshPlayback()
                if self.playback?.isPlaying != true {
                    self.pollTask = nil
                    return
                }
            }
        }
    }

    private func refreshPlayback() {
        guard let current = playback else { return }
        guard let state = audioPlayer.playbackState() else {
            stopPlayback()
            return
        }
        commitPlayback(state, recordID: current.recordID)
    }

    private func commitPlayback(_ state: DictationPlaybackState, recordID: UUID) {
        playback = RecordPlaybackUIState(
            recordID: recordID,
            isPlaying: state.isPlaying,
            currentTime: state.currentTime,
            duration: state.duration
        )
        if state.isPlaying {
            if pollTask == nil {
                startPlaybackPolling()
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func presentToast(_ kind: RecordsToastKind) {
        uiState.toast = RecordsToastState(id: UUID(), kind: kind)
    }

    func presentMissingRouteToast() {
        presentToast(.routeRecordMissing)
    }

}
