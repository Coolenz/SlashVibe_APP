import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

@MainActor
enum RecordsComposition {
    struct Bundle {
        let store: SQLiteDictationRecordStore
        let audioRecorder: WAVDictationAudioRecorder
        let audioPlayer: AVDictationAudioPlayer
        let audioWaveformReader: AVDictationAudioWaveformReader
        let coordinator: DictationHistoryCoordinator
    }

    static func make(database: AppSQLiteDatabase) -> Bundle {
        let store = SQLiteDictationRecordStore(database: database)
        let audioRecorder = WAVDictationAudioRecorder()
        let audioPlayer = AVDictationAudioPlayer()
        let audioWaveformReader = AVDictationAudioWaveformReader()
        let coordinator = DictationHistoryCoordinator(
            store: store,
            logHandler: { message in
                // Persisted data failures must be visible (AGENTS priority: persisted data)
                SlashVibeLog.log(message, category: .voice, level: .error)
            }
        )
        return Bundle(
            store: store,
            audioRecorder: audioRecorder,
            audioPlayer: audioPlayer,
            audioWaveformReader: audioWaveformReader,
            coordinator: coordinator
        )
    }
}
