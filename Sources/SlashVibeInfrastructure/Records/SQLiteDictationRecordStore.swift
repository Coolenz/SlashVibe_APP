import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// SQLite adapter for dictation records.
/// It accesses only the `dictation_records` table in the unified `AppSQLiteDatabase`, and is also responsible for the file lifecycle of
/// the audio directory: when a record is evicted / deleted, its audio file is deleted as a pair.
/// This actor is the sole writer of the `dictation_records` table; the insert → evict sequence is serialized inside the actor,
/// with no extra transaction wrapper needed; excess rows left by a crash are evicted again on the next append.
public actor SQLiteDictationRecordStore: DictationRecordStore {
    private let database: AppSQLiteDatabase
    private let audioDirectoryURL: URL
    private let fileManager: FileManager

    public init(
        database: AppSQLiteDatabase,
        audioDirectoryURL: URL = DictationRecordPaths.audioDirectoryURL(),
        fileManager: FileManager = .default
    ) {
        self.database = database
        self.audioDirectoryURL = audioDirectoryURL
        self.fileManager = fileManager
    }

    public func append(_ record: DictationRecord) async throws {
        do {
            try await database.execute(
                """
                INSERT INTO dictation_records (id, created_at, duration_seconds, raw_text, polished_text, audio_file_name, audio_bytes, attempt_count, polish_changed, polish_status, server_session_id, no_speech, interrupted, variant, second_pass, source_bundle_identifier, source_app_name, source_scene, source_match_source)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(record.id.uuidString),
                    .double(record.createdAt.timeIntervalSince1970),
                    .double(record.duration),
                    .text(record.rawText),
                    .text(record.polishedText ?? ""),
                    .text(record.audioFileName ?? ""),
                    .int(Int64(record.audioBytes ?? -1)),
                    .int(Int64(record.attemptCount)),
                    .int(Self.encodePolishChanged(record.polishChanged)),
                    .text(record.polishStatus?.rawValue ?? ""),
                    .text(record.serverSessionID ?? ""),
                    .int(record.noSpeech ? 1 : 0),
                    .int(record.interrupted ? 1 : 0),
                    .text(record.variant ?? ""),
                    .text(record.secondPass ?? ""),
                    .text(record.sourceContext?.bundleIdentifier ?? ""),
                    .text(record.sourceContext?.appName ?? ""),
                    .text(record.sourceContext?.scene.rawValue ?? ""),
                    .text(record.sourceContext?.matchedBy.rawValue ?? ""),
                ]
            )
            let evictedFileNames = try await audioFileNamesBeyondLimit()
            if !evictedFileNames.isEmpty {
                try await database.execute(
                    """
                    DELETE FROM dictation_records
                    WHERE id NOT IN (
                        SELECT id FROM dictation_records
                        ORDER BY created_at DESC, rowid DESC
                        LIMIT ?
                    );
                    """,
                    bindings: [.int(Int64(DictationRecordLimit.maxRecords))]
                )
                for fileName in evictedFileNames {
                    Self.removeAudioFile(named: fileName, in: audioDirectoryURL, fileManager: fileManager)
                }
            }
        } catch {
            throw map(error)
        }
    }

    public func latestRecords() async throws -> [DictationRecord] {
        let sql = """
        SELECT id, created_at, duration_seconds, raw_text, polished_text, audio_file_name, audio_bytes, attempt_count, polish_changed, polish_status, server_session_id, no_speech, interrupted, variant, second_pass, source_bundle_identifier, source_app_name, source_scene, source_match_source
        FROM dictation_records
        ORDER BY created_at DESC, rowid DESC
        LIMIT ?;
        """
        do {
            let rows = try await database.query(
                sql,
                bindings: [.int(Int64(DictationRecordLimit.maxRecords))]
            )
            return try rows.compactMap(Self.record(from:))
        } catch {
            throw map(error)
        }
    }

    public func deleteRecord(id: UUID) async throws {
        do {
            let rows = try await database.query(
                "SELECT audio_file_name FROM dictation_records WHERE id = ?;",
                bindings: [.text(id.uuidString)]
            )
            guard let row = rows.first else {
                throw DictationRecordError.recordNotFound
            }
            let changes = try await database.execute(
                "DELETE FROM dictation_records WHERE id = ?;",
                bindings: [.text(id.uuidString)]
            )
            guard changes > 0 else {
                throw DictationRecordError.recordNotFound
            }
            if let fileName = Self.nonEmpty(row.textValue(at: 0)) {
                Self.removeAudioFile(named: fileName, in: audioDirectoryURL, fileManager: fileManager)
            }
        } catch let error as DictationRecordError {
            throw error
        } catch {
            throw map(error)
        }
    }

    public func deleteAllRecords() async throws {
        do {
            try await database.execute("DELETE FROM dictation_records;")
            Self.removeAllAudioFiles(in: audioDirectoryURL, fileManager: fileManager)
        } catch {
            throw map(error)
        }
    }

    public func audioFileURL(forFileName fileName: String) async -> URL? {
        let url = audioDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    public func updateRecord(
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
        do {
            let changes = try await database.execute(
                """
                UPDATE dictation_records
                SET raw_text = ?, polished_text = ?, attempt_count = ?, polish_changed = ?, polish_status = ?, server_session_id = ?, interrupted = ?, variant = ?, second_pass = ?
                WHERE id = ?;
                """,
                bindings: [
                    .text(rawText),
                    .text(polishedText ?? ""),
                    .int(Int64(attemptCount)),
                    .int(Self.encodePolishChanged(polishChanged)),
                    .text(polishStatus?.rawValue ?? ""),
                    .text(serverSessionID ?? ""),
                    .int(interrupted ? 1 : 0),
                    .text(variant ?? ""),
                    .text(secondPass ?? ""),
                    .text(id.uuidString),
                ]
            )
            guard changes > 0 else {
                throw DictationRecordError.recordNotFound
            }
            return try await record(forID: id)
        } catch let error as DictationRecordError {
            throw error
        } catch {
            throw map(error)
        }
    }

    public func loadAudioPCM(for record: DictationRecord) async -> DictationAudioPCM? {
        guard let fileName = record.audioFileName else { return nil }
        let url = audioDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return Self.parseWAVPCM(data)
    }

    // MARK: - Internal

    /// Audio file names of records that fall outside the retention window (SQLiteBindingValue has no null; an empty string means no audio).
    private func audioFileNamesBeyondLimit() async throws -> [String] {
        let sql = """
        SELECT audio_file_name FROM dictation_records
        WHERE audio_file_name != ''
          AND id NOT IN (
              SELECT id FROM dictation_records
              ORDER BY created_at DESC, rowid DESC
              LIMIT ?
          );
        """
        let rows = try await database.query(
            sql,
            bindings: [.int(Int64(DictationRecordLimit.maxRecords))]
        )
        return rows.compactMap { Self.nonEmpty($0.textValue(at: 0)) }
    }

    private nonisolated static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    /// Parses the canonical 44-byte header (RIFF/WAVE/fmt 16/data) written by this store's companion WAV recorder.
    private nonisolated static func parseWAVPCM(_ data: Data) -> DictationAudioPCM? {
        guard data.count > 44 else { return nil }
        func asciiRange(_ range: Range<Int>) -> String? {
            String(data: data.subdata(in: range), encoding: .ascii)
        }
        func littleEndianUInt32(at offset: Int) -> UInt32 {
            let base = data.startIndex + offset
            return UInt32(data[base])
                | (UInt32(data[base + 1]) << 8)
                | (UInt32(data[base + 2]) << 16)
                | (UInt32(data[base + 3]) << 24)
        }
        func littleEndianUInt16(at offset: Int) -> UInt16 {
            let base = data.startIndex + offset
            return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
        }
        guard asciiRange(0..<4) == "RIFF",
              asciiRange(8..<12) == "WAVE",
              asciiRange(12..<16) == "fmt ",
              asciiRange(36..<40) == "data",
              littleEndianUInt16(at: 20) == 1,          // PCM
              littleEndianUInt16(at: 22) == 1,          // mono
              littleEndianUInt16(at: 34) == 16          // s16
        else { return nil }
        let sampleRate = Int(littleEndianUInt32(at: 24))
        let declaredDataBytes = Int(littleEndianUInt32(at: 40))
        guard sampleRate > 0, declaredDataBytes > 0, 44 + declaredDataBytes <= data.count else { return nil }
        let pcmStart = data.startIndex + 44
        let pcmEnd = pcmStart + declaredDataBytes
        return DictationAudioPCM(data: data.subdata(in: pcmStart..<pcmEnd), sampleRate: sampleRate)
    }

    private nonisolated static func record(from row: SQLiteRow) throws -> DictationRecord? {
        guard let idString = row.textValue(at: 0),
              let id = UUID(uuidString: idString),
              let createdAtSeconds = row.doubleValue(at: 1),
              let duration = row.doubleValue(at: 2),
              let rawText = row.textValue(at: 3) else {
            return nil
        }
        return DictationRecord(
            id: id,
            createdAt: Date(timeIntervalSince1970: createdAtSeconds),
            duration: duration,
            rawText: rawText,
            polishedText: nonEmpty(row.textValue(at: 4)),
            audioFileName: nonEmpty(row.textValue(at: 5)),
            audioBytes: decodeAudioBytes(row.intValue(at: 6)),
            attemptCount: row.intValue(at: 7) ?? 0,
            polishChanged: decodePolishChanged(row.intValue(at: 8)),
            polishStatus: VoicePolishStatus(rawValue: nonEmpty(row.textValue(at: 9)) ?? ""),
            serverSessionID: nonEmpty(row.textValue(at: 10)),
            noSpeech: (row.intValue(at: 11) ?? 0) != 0,
            interrupted: (row.intValue(at: 12) ?? 0) != 0,
            variant: nonEmpty(row.textValue(at: 13)),
            secondPass: nonEmpty(row.textValue(at: 14)),
            sourceContext: try sourceContext(from: row)
        )
    }

    private nonisolated static func sourceContext(from row: SQLiteRow) throws -> DictationSourceContext? {
        let bundleID = nonEmpty(row.textValue(at: 15))
        let name = nonEmpty(row.textValue(at: 16))
        let sceneValue = nonEmpty(row.textValue(at: 17))
        let matchValue = nonEmpty(row.textValue(at: 18))
        if bundleID == nil, name == nil, sceneValue == nil, matchValue == nil { return nil }
        guard let bundleID, let sceneValue, let scene = Scene(rawValue: sceneValue),
              let matchValue, let matchedBy = SceneMatchOrigin(rawValue: matchValue) else {
            throw DictationRecordError.persistenceFailed
        }
        return DictationSourceContext(bundleIdentifier: bundleID, appName: name, scene: scene, matchedBy: matchedBy)
    }

    /// Three-state encoding of polish execution status: nil → -1 (not executed), false → 0, true → 1.
    /// The binding enum has no null, so -1 stands for "not executed"; the column NOT NULL DEFAULT -1 is compatible with old rows.
    private nonisolated static func encodePolishChanged(_ value: Bool?) -> Int64 {
        switch value {
        case nil: return -1
        case false: return 0
        case true: return 1
        }
    }

    private nonisolated static func decodePolishChanged(_ raw: Int?) -> Bool? {
        switch raw {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }

    /// Audio byte count encoding: nil → -1 (old record/unknown; the derived state treats it as having audio), otherwise the original value.
    private nonisolated static func decodeAudioBytes(_ raw: Int?) -> Int? {
        guard let raw, raw >= 0 else { return nil }
        return raw
    }

    private func record(forID id: UUID) async throws -> DictationRecord {
        let sql = """
        SELECT id, created_at, duration_seconds, raw_text, polished_text, audio_file_name, audio_bytes, attempt_count, polish_changed, polish_status, server_session_id, no_speech, interrupted, variant, second_pass, source_bundle_identifier, source_app_name, source_scene, source_match_source
        FROM dictation_records
        WHERE id = ?;
        """
        let rows = try await database.query(sql, bindings: [.text(id.uuidString)])
        guard let record = try rows.first.flatMap(Self.record(from:)) else {
            throw DictationRecordError.persistenceFailed
        }
        return record
    }

    private nonisolated static func removeAudioFile(
        named fileName: String,
        in directoryURL: URL,
        fileManager: FileManager
    ) {
        let url = directoryURL.appendingPathComponent(fileName, isDirectory: false)
        try? fileManager.removeItem(at: url)
    }

    private nonisolated static func removeAllAudioFiles(in directoryURL: URL, fileManager: FileManager) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for entry in entries {
            try? fileManager.removeItem(at: entry)
        }
    }

    private func map(_ error: Error) -> DictationRecordError {
        _ = error
        return .persistenceFailed
    }
}
