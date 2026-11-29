import AppKit
import SlashVibeDomain
import SwiftUI
import Testing
@testable import SlashVibeApp

/// The test host is built by Xcode and does not carry `libSlashVibeFirmwareScreen.dylib` (only `build_app.sh --firmware-screen` packages it):
/// the sort picker in Settings › Device must still lay out normally — without the rendering library no preview screen is placed, rather than crashing on the missing library.
@Suite
@MainActor
struct DeviceFirmwareScreenTests {
    @Test
    func rendererIsUnavailableWhenTheBundleHasNoFirmwareLibrary() {
        let bundled = Bundle.main.privateFrameworksURL
            .map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("libSlashVibeFirmwareScreen.dylib").path) }
            ?? false
        #expect((DeviceFirmwareRenderer.shared != nil) == bundled)
    }
}
