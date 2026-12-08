import AppKit
import SlashVibeDomain
import SwiftUI
import Testing
@testable import SlashVibeApp

/// The test host is built by Xcode and does not carry `libSlashVibeFirmwareScreen.dylib` in its bundle (only `build_app.sh --firmware-screen` packages it);
/// the test runners name a library built outside the bundle when there is one (`SLASHVIBE_FIRMWARE_SCREEN_LIBRARY`).
/// The sort picker in Settings › Device must still lay out normally — without the rendering library no preview screen is placed, rather than crashing on the missing library.
@Suite
@MainActor
struct DeviceFirmwareScreenTests {
    @Test
    func rendererIsUnavailableWhenNoFirmwareLibraryIsReachable() {
        #expect((DeviceFirmwareRenderer.shared != nil) == DeviceFirmwareRenderer.libraryIsReachable)
    }
}
