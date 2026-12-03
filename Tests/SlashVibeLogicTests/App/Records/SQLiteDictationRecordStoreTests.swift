import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

@Suite("SQLiteDictationRecordStore")
struct SQLiteDictationRecordStoreTests {
    @Test
    func sourceContextRoundTripsAfterReopenAndRetry() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }
        let source = DictationSourceContext(bundleIdentifier: "com.google.Chrome", appName: "Gmail", scene: .email, matchedBy: .url)
        let record = DictationRecord(id: UUID(), createdAt: Date(), duration: 4, rawText: "", polishedText: nil,
                                     audioFileName: "a.wav", sourceContext: source)
        try await fixture.store.append(record)
        let reopened = SQLiteDictationRecordStore(database: try AppSQLiteDatabase(databaseURL: fixture.root.appendingPathComponent("records.sqlite")), audioDirectoryURL: fixture.audioDirectory)
        #expect(try await reopened.latestRecords().first?.sourceContext == source)
        let updated = try await reopened.updateRecord(id: record.id, rawText: "retried", polishedText: nil, attemptCount: 1,
                                                      polishChanged: nil, polishStatus: nil, serverSessionID: "retry", variant: nil, secondPass: nil)
        #expect(updated.sourceContext == source)
        #expect(try await fixture.store.latestRecords().first?.sourceContext == source)
    }

    @Test
    func legacyVersionSixDatabaseGainsInterruptedColumn() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }
        // Simulate a pre-v0.3.9 existing library: every table has the baseline shape (transcription records 18 columns, no interrupted; dictionary has no source,
        // no dictionary_rejected_learned) + user_version pinned at 6; all later migrations must run on top of it.
        try await fixture.database.execute("DROP TABLE dictation_records;", bindings: [])
        try await fixture.database.execute("DROP TABLE dictionary_entries;", bindings: [])
        try await fixture.database.execute("DROP TABLE IF EXISTS dictionary_rejected_learned;", bindings: [])
        for statement in AppDatabaseSchemaRegistry.recordsStatements + AppDatabaseSchemaRegistry.dictionaryStatements {
            try await fixture.database.execute(statement, bindings: [])
        }
        try await fixture.database.execute("PRAGMA user_version = 6;", bindings: [])

        let reopened = SQLiteDictationRecordStore(
            database: try AppSQLiteDatabase(databaseURL: fixture.root.appendingPathComponent("records.sqlite")),
            audioDirectoryURL: fixture.audioDirectory
        )
        try await reopened.append(makeRecord(text: "written after upgrade", audioFileName: "up.wav", audioBytes: 44 + 3_200))
        let loaded = try await reopened.latestRecords().first
        #expect(loaded?.rawText == "written after upgrade")
        #expect(loaded?.interrupted == false)
    }

    @Test
    func malformedSourceShowsPersistenceFailure() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }
        let record = makeRecord(text: "original")
        try await fixture.store.append(record)
        try await fixture.database.execute("UPDATE dictation_records SET source_bundle_identifier = 'com.example', source_scene = 'invalid' WHERE id = ?;", bindings: [.text(record.id.uuidString)])
        await #expect(throws: DictationRecordError.persistenceFailed) {
            try await fixture.store.latestRecords()
        }
    }

    @Test
    func appendAndLatestRecordsReturnNewestFirst() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        let first = makeRecord(text: "first", offset: -60)
        let second = makeRecord(text: "second", offset: -30)
        let third = makeRecord(text: "third")
        try await fixture.store.append(first)
        try await fixture.store.append(second)
        try await fixture.store.append(third)

        let records = try await fixture.store.latestRecords()
        #expect(records.map(\.rawText) == ["third", "second", "first"])
        #expect(records.first?.id == third.id)
    }

    @Test
    func audioBytesRoundTripsAndDrivesEmptyRecordingStatus() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        // One empty recording (placeholder shell, 44 bytes) and one with real audio;
        // old records with audioBytes = nil (column default -1) are treated as having audio, derived back to failedPendingRetry
        try await fixture.store.append(makeRecord(text: "", audioFileName: "empty.wav", audioBytes: 44))
        try await fixture.store.append(makeRecord(text: "", audioFileName: "real.wav", audioBytes: 3_244))
        try await fixture.store.append(makeRecord(text: "", audioFileName: "legacy.wav"))

        let loaded = try await fixture.store.latestRecords()
        #expect(loaded.first { $0.audioFileName == "empty.wav" }?.audioBytes == 44)
        #expect(loaded.first { $0.audioFileName == "empty.wav" }?.status == .emptyRecording)
        #expect(loaded.first { $0.audioFileName == "real.wav" }?.audioBytes == 3_244)
        #expect(loaded.first { $0.audioFileName == "real.wav" }?.status == .failedPendingRetry)
        #expect(loaded.first { $0.audioFileName == "legacy.wav" }?.audioBytes == nil)
        #expect(loaded.first { $0.audioFileName == "legacy.wav" }?.status == .failedPendingRetry)
    }

    @Test
    func polishStatusRoundTrips() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        try await fixture.store.append(makeRecord(text: "a", polishStatus: nil))
        try await fixture.store.append(makeRecord(text: "b", polishStatus: .ok))
        try await fixture.store.append(makeRecord(text: "c", polishStatus: .failed))

        let loaded = try await fixture.store.latestRecords()
        #expect(loaded.first { $0.rawText == "a" }?.polishStatus == nil)
        #expect(loaded.first { $0.rawText == "b" }?.polishStatus == .ok)
        #expect(loaded.first { $0.rawText == "c" }?.polishStatus == .failed)
    }

    @Test
    func appendBeyondLimitEvictsOldestRecordsAndAudioFiles() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        // First fill to the limit (with audio), then append one more → the oldest is evicted and its audio file deleted
        var appended: [DictationRecord] = []
        for index in 0..<DictationRecordLimit.maxRecords {
            let record = makeRecord(
                text: "record-\(index)",
                offset: TimeInterval(-1_000 + index),
                audioFileName: "dictation-\(index).wav"
            )
            try fixture.createAudioFile(named: "dictation-\(index).wav")
            try await fixture.store.append(record)
            appended.append(record)
        }

        let newest = makeRecord(text: "newest")
        try await fixture.store.append(newest)

        let records = try await fixture.store.latestRecords()
        #expect(records.count == DictationRecordLimit.maxRecords)
        #expect(records.first?.id == newest.id)
        #expect(records.contains { $0.id == appended[0].id } == false)
        #expect(records.contains { $0.id == appended[1].id } == true)

        #expect(fixture.audioFileExists(named: "dictation-0.wav") == false)
        #expect(fixture.audioFileExists(named: "dictation-1.wav") == true)
    }

    @Test
    func deleteRecordRemovesRowAndAudioFile() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        let record = makeRecord(text: "to delete", audioFileName: "dictation-del.wav")
        try fixture.createAudioFile(named: "dictation-del.wav")
        try await fixture.store.append(record)

        try await fixture.store.deleteRecord(id: record.id)

        let records = try await fixture.store.latestRecords()
        #expect(records.isEmpty)
        #expect(fixture.audioFileExists(named: "dictation-del.wav") == false)
    }

    @Test
    func updateRecordTransfersTextAndAttemptKeepingAudio() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        let record = makeRecord(
            text: "",
            audioFileName: "dictation-retry.wav"
        )
        try fixture.createAudioFile(named: "dictation-retry.wav")
        try await fixture.store.append(record)
        #expect(try await fixture.store.latestRecords()[0].status == .failedPendingRetry)

        let updated = try await fixture.store.updateRecord(
            id: record.id,
            rawText: "text from retry",
            polishedText: nil,
            attemptCount: 1,
            polishChanged: false,
            polishStatus: nil,
            serverSessionID: "retry-sess",
            variant: "v2",
            secondPass: "used"
        )

        #expect(updated.rawText == "text from retry")
        #expect(updated.attemptCount == 1)
        #expect(updated.polishChanged == false)
        #expect(updated.status == .delivered)
        #expect(updated.audioFileName == "dictation-retry.wav")
        // Retry overwrite: updateRecord writes the new server-side session id and the second-pass conclusion; variant keeps the original value
        #expect(updated.serverSessionID == "retry-sess")
        #expect(updated.variant == "v2")
        #expect(updated.secondPass == "used")
        // Audio file stays untouched during the retry transfer
        #expect(fixture.audioFileExists(named: "dictation-retry.wav") == true)
    }

    @Test
    func updateRecordKeepsTheInterruptedMarkerWhenTheRetryFailed() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        let interrupted = DictationRecord(
            id: UUID(),
            createdAt: Date(),
            duration: 3.2,
            rawText: "First half",
            polishedText: nil,
            audioFileName: "dictation-interrupted.wav",
            interrupted: true
        )
        try fixture.createAudioFile(named: "dictation-interrupted.wav")
        try await fixture.store.append(interrupted)
        #expect(try await fixture.store.latestRecords()[0].status == .recognitionInterrupted)

        // A failed retry passes the record's current marker: the first-half text must not be derived as delivered
        let stillInterrupted = try await fixture.store.updateRecord(
            id: interrupted.id,
            rawText: interrupted.rawText,
            polishedText: nil,
            attemptCount: 1,
            polishChanged: nil,
            polishStatus: nil,
            serverSessionID: nil,
            variant: nil,
            secondPass: nil,
            interrupted: true
        )
        #expect(stillInterrupted.status == .recognitionInterrupted)
        #expect(stillInterrupted.interrupted)
        #expect(stillInterrupted.attemptCount == 1)

        // A successful retry clears the marker
        let delivered = try await fixture.store.updateRecord(
            id: interrupted.id,
            rawText: "First half and the rest",
            polishedText: nil,
            attemptCount: 2,
            polishChanged: nil,
            polishStatus: nil,
            serverSessionID: "retry-sess",
            variant: nil,
            secondPass: nil
        )
        #expect(delivered.status == .delivered)
        #expect(delivered.interrupted == false)
    }

    @Test
    func loadAudioPCMReturnsPCMAndSampleRateFromWAV() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        let recorder = WAVDictationAudioRecorder(directoryURL: fixture.audioDirectory)
        let session = recorder.startRecording(sampleRate: 48_000)
        let pcm = Data(repeating: 0x5A, count: 9_600)
        session.append(pcm)
        let file = await session.finish(retention: .full)
        #expect(file != nil)

        let record = makeRecord(text: "", audioFileName: file?.fileName)
        try await fixture.store.append(record)

        let loaded = await fixture.store.loadAudioPCM(for: record)
        #expect(loaded != nil)
        #expect(loaded?.sampleRate == 48_000)
        #expect(loaded?.data == pcm)
    }

}

// MARK: - Fixture

private struct StoreFixture {
    let root: URL
    let audioDirectory: URL
    let database: AppSQLiteDatabase
    let store: SQLiteDictationRecordStore

    func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func createAudioFile(named fileName: String) throws {
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let url = audioDirectory.appendingPathComponent(fileName, isDirectory: false)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try Data(repeating: 0x01, count: 16).write(to: url)
    }

    func audioFileExists(named fileName: String) -> Bool {
        let url = audioDirectory.appendingPathComponent(fileName, isDirectory: false)
        return FileManager.default.fileExists(atPath: url.path)
    }
}

private func makeFixture() -> StoreFixture {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("dictation-records-\(UUID().uuidString)", isDirectory: true)
    let audioDirectory = root.appendingPathComponent("audio", isDirectory: true)
    let database = try! AppSQLiteDatabase(
        databaseURL: root.appendingPathComponent("records.sqlite", isDirectory: false)
    )
    return StoreFixture(
        root: root,
        audioDirectory: audioDirectory,
        database: database,
        store: SQLiteDictationRecordStore(database: database, audioDirectoryURL: audioDirectory)
    )
}

private func makeRecord(
    text: String,
    offset: TimeInterval = 0,
    audioFileName: String? = nil,
    audioBytes: Int? = nil,
    noSpeech: Bool = false,
    polishChanged: Bool? = nil,
    polishStatus: VoicePolishStatus? = nil
) -> DictationRecord {
    DictationRecord(
        id: UUID(),
        createdAt: Date().addingTimeInterval(offset),
        duration: 3.2,
        rawText: text,
        polishedText: nil,
        audioFileName: audioFileName,
        audioBytes: audioBytes,
        polishChanged: polishChanged,
        polishStatus: polishStatus,
        noSpeech: noSpeech
    )
}
