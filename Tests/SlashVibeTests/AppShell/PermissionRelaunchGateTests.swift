import Testing
import SlashVibeDeviceProtocols
@testable import SlashVibeApp

@MainActor
@Suite
struct PermissionRelaunchGateTests {
    @Test func backgroundGrantWaitsForUserToReturn() {
        var reasons: [String] = []
        let gate = PermissionRelaunchGate { reasons.append($0) }
        gate.permissionGranted(reason: "screen recording", applicationIsActive: false)
        gate.applicationBecameActive(applicationIsActive: false)
        #expect(reasons.isEmpty)
        gate.applicationBecameActive(applicationIsActive: true)
        #expect(reasons == ["screen recording"])
    }
    @Test func foregroundGrantAndMultiplePermissionsRelaunchOnlyOnce() {
        var reasons: [String] = []
        let gate = PermissionRelaunchGate { reasons.append($0) }
        gate.permissionGranted(reason: "screen recording", applicationIsActive: true)
        gate.permissionGranted(reason: "accessibility", applicationIsActive: true)
        gate.applicationBecameActive(applicationIsActive: true)
        #expect(reasons == ["screen recording"])
    }

    @Test func accessibilityGrantAndReturnKeepTheSameProcess() {
        var reasons: [String] = []
        let gate = PermissionRelaunchGate { reasons.append($0) }
        gate.permissionGranted(reason: "accessibility", applicationIsActive: false)
        gate.applicationBecameActive(applicationIsActive: true)
        gate.permissionGranted(reason: "accessibility", applicationIsActive: true)
        #expect(reasons.isEmpty)
        gate.permissionGranted(reason: "screen recording", applicationIsActive: false)
        gate.applicationBecameActive(applicationIsActive: true)
        #expect(reasons == ["screen recording"])
    }
}
