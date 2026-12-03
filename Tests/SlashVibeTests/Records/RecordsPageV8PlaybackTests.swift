import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import Testing
@testable import SlashVibeApp

@Suite
@MainActor
struct RecordsPageV8PlaybackTests {
    @Test
    func scrubPreviewPersistsUntilMatchingSeekCompletes() {
        var state = RecordsWaveformScrubState()

        state.update(fraction: 0.8)
        let generation = state.end(fraction: 0.8)

        #expect(state.previewFraction == 0.8)

        state.completeSeek(generation: generation)

        #expect(state.previewFraction == nil)
    }

    @Test
    func metaControlOwnsPlayPauseAndCloseLifecycle() async throws {
        let fixture = makeFixture()
        let model = fixture.model
        await model.load()

        await model.togglePlayback(for: fixture.record)
        #expect(model.playback?.recordID == fixture.record.id)
        #expect(model.playback?.isPlaying == true)

        await model.togglePlayback(for: fixture.record)
        #expect(model.playback?.isPlaying == false)

        model.stopPlayback()
        #expect(model.playback == nil)
        #expect(fixture.player.stopCount == 1)
    }

    @Test
    func seekingToEndClosesPlaybackInsteadOfLeavingPausedZeroState() async {
        let fixture = makeFixture()
        let model = fixture.model
        await model.load()
        await model.togglePlayback(for: fixture.record)

        await model.seekPlayback(for: fixture.record, to: 10)

        #expect(model.playback == nil)
        #expect(fixture.player.seekCount == 0)
        #expect(fixture.player.stopCount == 1)
    }

    private func makeFixture() -> (
        record: DictationRecord,
        player: PlaybackDouble,
        model: RecordsPageModel
    ) {
        let record = makeRecord(fileName: "record.wav")
        let url = URL(fileURLWithPath: "/tmp/record.wav")
        let store = PlaybackRecordStore(
            records: [record],
            urls: ["record.wav": url]
        )
        let player = PlaybackDouble(durations: [url: 10])
        return (record, player, makeModel(store: store, player: player))
    }

    private func makeModel(
        store: PlaybackRecordStore,
        player: PlaybackDouble
    ) -> RecordsPageModel {
        RecordsPageModel(
            coordinator: DictationHistoryCoordinator(store: store),
            audioPlayer: player,
            waveformReader: StubWaveformReader()
        )
    }
}

private struct StubWaveformReader: DictationAudioWaveformSource {
    func peaks(url: URL, barCount: Int) throws -> [Float] {
        [Float](repeating: 0.5, count: barCount)
    }
}

private final class PlaybackDouble: DictationAudioPlaybackPort, @unchecked Sendable {
    private let durations: [URL: TimeInterval]
    private var currentURL: URL?
    private var state: DictationPlaybackState?
    private(set) var stopCount = 0
    private(set) var seekCount = 0

    init(durations: [URL: TimeInterval]) {
        self.durations = durations
    }

    func togglePlayback(url: URL) -> DictationPlaybackState? {
        guard let duration = durations[url] else {
            state = nil
            currentURL = nil
            return nil
        }
        let currentTime = currentURL == url ? state?.currentTime ?? 0 : 0
        let isPlaying = currentURL == url ? !(state?.isPlaying ?? false) : true
        currentURL = url
        state = DictationPlaybackState(
            isPlaying: isPlaying,
            currentTime: currentTime,
            duration: duration
        )
        return state
    }

    func seekPlayback(url: URL, to time: TimeInterval) -> DictationPlaybackState? {
        seekCount += 1
        guard let duration = durations[url] else {
            state = nil
            currentURL = nil
            return nil
        }
        currentURL = url
        state = DictationPlaybackState(
            isPlaying: state?.isPlaying == true,
            currentTime: min(max(time, 0), duration),
            duration: duration
        )
        return state
    }

    func stopPlayback() {
        stopCount += 1
        currentURL = nil
        state = nil
    }

    func playbackState() -> DictationPlaybackState? {
        state
    }

    func finish() {
        currentURL = nil
        state = nil
    }
}

actor PlaybackRecordStore: DictationRecordStore {
    private var records: [DictationRecord]
    private let urls: [String: URL]

    init(records: [DictationRecord], urls: [String: URL]) {
        self.records = records
        self.urls = urls
    }

    func append(_ record: DictationRecord) {
        records.insert(record, at: 0)
    }

    func latestRecords() -> [DictationRecord] {
        records
    }

    func deleteRecord(id: UUID) throws {
        guard records.contains(where: { $0.id == id }) else {
            throw DictationRecordError.recordNotFound
        }
        records.removeAll { $0.id == id }
    }

    func deleteAllRecords() {
        records = []
    }

    func audioFileURL(forFileName fileName: String) -> URL? {
        urls[fileName]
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
    ) throws -> DictationRecord {
        guard let record = records.first(where: { $0.id == id }) else {
            throw DictationRecordError.recordNotFound
        }
        return record
    }

    func loadAudioPCM(for record: DictationRecord) -> DictationAudioPCM? {
        nil
    }
}

private func makeRecord(fileName: String) -> DictationRecord {
    DictationRecord(
        id: UUID(),
        createdAt: Date(timeIntervalSince1970: 1),
        duration: 10,
        rawText: "Delivered text",
        polishedText: nil,
        audioFileName: fileName
    )
}
