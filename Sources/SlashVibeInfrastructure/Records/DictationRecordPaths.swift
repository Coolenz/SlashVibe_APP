import Foundation

/// Dictation record audio directory: `<App data directory>/DictationRecords/` (`AppSupportPaths.root`).
/// Files are written by `WAVDictationAudioRecorder` and cleaned up by `SQLiteDictationRecordStore` on eviction/deletion.
public enum DictationRecordPaths {
    public static func audioDirectoryURL(fileManager: FileManager = .default) -> URL {
        AppSupportPaths.root(fileManager: fileManager)
            .appendingPathComponent("DictationRecords", isDirectory: true)
    }
}
