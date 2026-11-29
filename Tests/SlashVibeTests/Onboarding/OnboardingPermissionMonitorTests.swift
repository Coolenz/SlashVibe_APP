import SlashVibeDeviceProtocols
import AppKit
import Combine
import Testing
@testable import SlashVibeApp

@Suite("OnboardingPermissionMonitor")
@MainActor
struct OnboardingPermissionMonitorTests {
    @Test func existingGrantDoesNotNotifyAtStartup() {
        let monitor = OnboardingPermissionMonitor(accessibilityCheck: { true })
        var count = 0
        let observation = monitor.observeAccessibilityGrant { count += 1 }
        defer { observation.cancel() }
        monitor.poll()
        monitor.poll()
        #expect(count == 0)
    }

    @Test func newAccessibilityGrantNotifiesExactlyOnce() {
        var granted = false
        let monitor = OnboardingPermissionMonitor(accessibilityCheck: { granted })
        var count = 0
        let observation = monitor.observeAccessibilityGrant { count += 1 }
        defer { observation.cancel() }
        monitor.poll()
        #expect(count == 0)
        granted = true
        monitor.poll()
        monitor.poll()
        #expect(count == 1)
        granted = false
        monitor.poll()
        granted = true
        monitor.poll()
        #expect(count == 1)
    }

    @Test func newScreenRecordingGrantRequestsExactlyOneRelaunch() {
        var granted = false
        let monitor = OnboardingPermissionMonitor(screenRecordingCheck: { granted })
        var count = 0
        let observation = monitor.observeScreenRecordingGrant { count += 1 }
        defer { observation.cancel() }
        monitor.poll()
        #expect(count == 0)
        granted = true
        monitor.poll()
        monitor.poll()
        granted = false
        monitor.poll()
        granted = true
        monitor.poll()
        #expect(count == 1)
    }

    enum FreshScreenRecordingOutcome: String, CaseIterable, Sendable {
        case denied
        case failed
        case cancelled
    }

    @Test(arguments: FreshScreenRecordingOutcome.allCases)
    func freshCheckWithoutGrantDoesNotPretendGrantedOrRelaunch(outcome: FreshScreenRecordingOutcome) async {
        enum Failure: Error { case unavailable }
        let monitor: OnboardingPermissionMonitor
        switch outcome {
        case .denied:
            monitor = OnboardingPermissionMonitor(
                screenRecordingCheck: { false }, freshScreenRecordingCheck: { false })
        case .failed:
            monitor = OnboardingPermissionMonitor(
                screenRecordingCheck: { false }, freshScreenRecordingCheck: { throw Failure.unavailable })
        case .cancelled:
            monitor = OnboardingPermissionMonitor(
                screenRecordingCheck: { false }, freshScreenRecordingCheck: { true })
        }
        var count = 0
        let observation = monitor.observeScreenRecordingGrant { count += 1 }
        defer { observation.cancel() }
        let refresh = Task { await monitor.refreshScreenRecordingGrant() }
        if outcome == .cancelled { refresh.cancel() }
        await refresh.value
        #expect(!monitor.screenRecordingGranted)
        #expect(count == 0)
    }

}
