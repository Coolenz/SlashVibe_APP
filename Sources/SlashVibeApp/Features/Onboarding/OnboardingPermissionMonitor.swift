import AVFoundation
import AppKit
import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

enum OnboardingPermissionState {
    case granted
    case denied
    case undetermined
}

/// Polling of the three permission states on the onboarding page. AX / Screen Recording have no reliable system notification,
/// held by the page or process lifecycle; polls every 0.75s and rechecks when returning to the app.
@MainActor
final class OnboardingPermissionMonitor: ObservableObject {
    @Published private(set) var microphone: OnboardingPermissionState = .undetermined
    @Published private(set) var accessibilityGranted: Bool
    @Published private(set) var screenRecordingGranted: Bool

    private var pollingCancellable: AnyCancellable?
    private var microphoneRequestPending = false
    private let accessibilityCheck: () -> Bool
    private let screenRecordingCheck: () -> Bool
    private let freshScreenRecordingCheck: (() async throws -> Bool)?
    private var freshScreenRecordingGranted = false
    private var screenRefreshTask: Task<Void, Never>?
    private var returnToAppCancellable: AnyCancellable?
    private weak var permissionWindow: NSWindow?
    private var previousWindowLevel: NSWindow.Level?
    private var permissionReturnPending = false
    private var showsSettingsGuide = false
    private let settingsGuide = OnboardingSettingsGuide()

    init(
        accessibilityCheck: @escaping () -> Bool = { AccessibilityPermissionManager.isTrusted() },
        screenRecordingCheck: @escaping () -> Bool = { ScreenRecordingPermissionManager.preflight() },
        freshScreenRecordingCheck: (() async throws -> Bool)? = nil
    ) {
        self.accessibilityCheck = accessibilityCheck
        self.accessibilityGranted = accessibilityCheck()
        self.screenRecordingCheck = screenRecordingCheck
        self.screenRecordingGranted = screenRecordingCheck()
        self.freshScreenRecordingCheck = freshScreenRecordingCheck
    }

    /// Already granted at cold start does not trigger; reports only this process's first false → true.
    func observeAccessibilityGrant(_ onGranted: @escaping () -> Void) -> AnyCancellable {
        $accessibilityGranted.removeDuplicates().dropFirst().filter { $0 }.prefix(1)
            .sink { _ in onGranted() }
    }

    func observeScreenRecordingGrant(_ onGranted: @escaping () -> Void) -> AnyCancellable {
        $screenRecordingGranted.removeDuplicates().dropFirst().filter { $0 }.prefix(1)
            .sink { _ in onGranted() }
    }

    func startPolling(showsSettingsGuide: Bool = false) {
        self.showsSettingsGuide = showsSettingsGuide
        guard pollingCancellable == nil else { return }
        poll()
        scheduleFreshScreenRecordingCheck()
        returnToAppCancellable = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.restoreRequestedWindowOnReturn()
                self?.poll()
                self?.scheduleFreshScreenRecordingCheck()
            }
        pollingCancellable = Timer.publish(every: 0.75, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.poll()
            }
    }

    func stopPolling() {
        settingsGuide.dismiss()
        pollingCancellable?.cancel()
        pollingCancellable = nil
        permissionReturnPending = false
        returnToAppCancellable?.cancel()
        returnToAppCancellable = nil
        screenRefreshTask?.cancel()
        screenRefreshTask = nil
        if let window = permissionWindow, let previousWindowLevel, window.level != previousWindowLevel {
            window.level = previousWindowLevel
        }
        permissionWindow = nil
        previousWindowLevel = nil
    }

    func poll() {
        let microphone = currentMicrophoneState()
        let accessibility = accessibilityCheck()
        let screenRecording = freshScreenRecordingGranted || screenRecordingCheck()
        if self.microphone != microphone { self.microphone = microphone }
        if accessibilityGranted != accessibility { accessibilityGranted = accessibility }
        if screenRecordingGranted != screenRecording { screenRecordingGranted = screenRecording }
        settingsGuide.updateGranted(accessibility: accessibility, screen: screenRecording, microphone: microphone == .granted)
    }

    func refreshScreenRecordingGrant() async {
        guard !screenRecordingGranted, let freshScreenRecordingCheck else { return }
        do {
            let granted = try await freshScreenRecordingCheck()
            guard !Task.isCancelled else { return }
            if granted {
                freshScreenRecordingGranted = true
                screenRecordingGranted = true
            }
        } catch {
            SlashVibeLog.log("screen permission fresh check failed: \(error)", category: .ui, level: .error)
        }
    }

    private func scheduleFreshScreenRecordingCheck() {
        guard screenRefreshTask == nil, !screenRecordingGranted, freshScreenRecordingCheck != nil else { return }
        screenRefreshTask = Task { [weak self] in
            await self?.refreshScreenRecordingGrant()
            if !Task.isCancelled { self?.screenRefreshTask = nil }
        }
    }

    /// Keep the normal level before System Settings takes focus, to avoid going up then down during the AX authorization round trip.
    static func preparePermissionRequestWindow(_ window: NSWindow?) {
        updatePermissionWindowLevel(window, applicationIsActive: NSApp.isActive)
    }

    static func updatePermissionWindowLevel(_ window: NSWindow?, applicationIsActive: Bool) {
        // Activation switching is managed by macOS for window order only, and does not fight for level through normal/floating round trips.
        guard let window, window.level != .normal else { return }
        window.level = .normal
    }

    /// The system dialog manages focus itself; the main window must not go floating then normal, which would cause a visible sink.
    static func prepareMicrophoneRequestWindow(_ window: NSWindow?) {
        preparePermissionRequestWindow(window)
    }

    static func restorePermissionWindowAfterDialog(window: NSWindow? = nil, applicationIsActive: Bool = NSApp.isActive) {
        let target = window
            ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
            ?? NSApp.mainWindow
            ?? NSApp.keyWindow
        updatePermissionWindowLevel(target, applicationIsActive: applicationIsActive)
        // macOS owns focus restoration. Ordering here races System Settings' closing transition.
    }

    /// Only an explicitly requested permission arms this one-shot window restoration.
    /// Activation by the user is respected; no global timer or app activation is used.
    func restoreRequestedWindowOnReturn(applicationIsActive: Bool = NSApp.isActive) {
        guard permissionReturnPending, applicationIsActive else { return }
        permissionReturnPending = false
        Self.restorePermissionWindowAfterDialog(window: permissionWindow, applicationIsActive: true)
    }

    func preparePermissionRequest(window suppliedWindow: NSWindow? = nil) {
        let window = suppliedWindow ?? permissionWindow ?? NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
        guard let window else { return }
        if permissionWindow == nil {
            permissionWindow = window
            previousWindowLevel = window.level
        }
        Self.preparePermissionRequestWindow(window)
        permissionReturnPending = true
    }

    /// Unlike a trip to Settings, the microphone prompt ends back in this exact window.
    /// Restore once from its completion callback; never elevate the window or poll for focus.
    static func finishMicrophoneRequest(window: NSWindow?, activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }) {
        guard let window, window.isVisible, !window.isMiniaturized else { return }
        activate()
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
    }

    func requestMicrophone() {
        guard !microphoneRequestPending else { return }
        guard currentMicrophoneState() == .undetermined else {
            poll()
            if microphone == .denied { openMicrophoneSettings() }
            return
        }
        preparePermissionRequest()
        Self.prepareMicrophoneRequestWindow(permissionWindow)
        microphoneRequestPending = true
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.poll()
                self.microphoneRequestPending = false
                self.permissionReturnPending = false
                Self.finishMicrophoneRequest(window: self.permissionWindow)
            }
        }
    }

    /// Show the system Screen Recording authorization prompt; restart is handled uniformly by the process lifecycle.
    func requestScreenRecording() {
        if showsSettingsGuide { settingsGuide.show(.screen) }
        preparePermissionRequest()
        ScreenRecordingPermissionManager.request()
        poll()
    }

    /// Show the system Accessibility authorization window (first time); after a denial the only path is System Settings.
    func requestAccessibility() {
        if showsSettingsGuide { settingsGuide.show(.accessibility) }
        preparePermissionRequest()
        _ = AccessibilityPermissionManager.requestTrustIfNeeded()
        poll()
    }

    func openAccessibilitySettings() {
        if showsSettingsGuide { settingsGuide.show(.accessibility) }
        preparePermissionRequest()
        AccessibilityPermissionManager.openSystemSettings()
    }

    func openScreenRecordingSettings() {
        if showsSettingsGuide { settingsGuide.show(.screen) }
        preparePermissionRequest()
        NSWorkspace.shared.open(
            URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            )!
        )
    }

    func openMicrophoneSettings() {
        if showsSettingsGuide { settingsGuide.show(.microphone) }
        preparePermissionRequest()
        NSWorkspace.shared.open(
            URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            )!
        )
    }

    private func currentMicrophoneState() -> OnboardingPermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .notDetermined:
            return .undetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .undetermined
        }
    }
}
