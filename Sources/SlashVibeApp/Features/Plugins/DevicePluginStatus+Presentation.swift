import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SwiftUI

extension DevicePluginStatus {
    var isRunning: Bool { process.isRunning }

    var isSpeechRecognition: Bool { manifest.kind == .speechRecognition }

    var pageURL: URL? {
        guard let directory, let entry = manifest.page?.entry else { return nil }
        let url = directory.appendingPathComponent(entry)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
