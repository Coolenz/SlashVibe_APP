import SlashVibeDeviceProtocols
import AppKit
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDomain

@Suite
@MainActor
struct HostDisplayPowerMonitorTests {

    @Test
    func allOnlineDisplaysMustSleepBeforeHostIsConsideredAsleep() throws {
        #expect(try HostDisplayPowerMonitor.aggregate([true, true]) == .asleep)
        #expect(try HostDisplayPowerMonitor.aggregate([true, false]) == .awake)
        #expect(try HostDisplayPowerMonitor.aggregate([false]) == .awake)
        #expect(throws: HostDisplayPowerMonitorError.noOnlineDisplays) {
            try HostDisplayPowerMonitor.aggregate([])
        }
    }

    @Test
    func powerNotificationsCannotBeLostToAStaleCoreGraphicsRead() async {
        let workspace = NotificationCenter()
        let application = NotificationCenter()
        let input = DisplayPowerTestInput()
        let monitor = HostDisplayPowerMonitor(workspaceNotifications: workspace,
            applicationNotifications: application, readState: { input.current },
            onChange: { input.delivered.append($0) })
        monitor.start()
        defer { monitor.stop() }
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        await drainNotifications()
        #expect(monitor.state == .asleep)
        #expect(input.delivered == [.awake, .asleep])
        input.current = .asleep
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        await drainNotifications()
        #expect(monitor.state == .awake)
        #expect(input.delivered == [.awake, .asleep, .awake])
    }

    @Test
    func addedAwakeDisplayReconcilesEarlierSleepWithoutAnotherPowerNotification() async throws {
        let workspace = NotificationCenter(), application = NotificationCenter()
        let input = DisplayTopologyTestInput(displays: [1: false])
        let monitor = HostDisplayPowerMonitor(workspaceNotifications: workspace,
            applicationNotifications: application,
            readState: { try HostDisplayPowerMonitor.aggregate(Array(input.displays.values)) },
            readDisplayIDs: { Set(input.displays.keys) }, reconciliationInterval: .milliseconds(10), onChange: { input.delivered.append($0) })
        monitor.start()
        defer { monitor.stop() }
        input.displays[1] = true
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        input.displays[2] = false
        application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await Task.sleep(for: .milliseconds(700))
        #expect(input.delivered == [.awake, .asleep, .awake])
    }

    @Test
    func removingOnlyAwakeDisplayReconcilesWithoutAnotherPowerNotification() async throws {
        let workspace = NotificationCenter(), application = NotificationCenter()
        let input = DisplayTopologyTestInput(displays: [1: false, 2: true])
        let monitor = HostDisplayPowerMonitor(workspaceNotifications: workspace,
            applicationNotifications: application,
            readState: { try HostDisplayPowerMonitor.aggregate(Array(input.displays.values)) },
            readDisplayIDs: { Set(input.displays.keys) }, reconciliationInterval: .milliseconds(10), onChange: { input.delivered.append($0) })
        monitor.start()
        defer { monitor.stop() }
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        input.displays.removeValue(forKey: 1)
        application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await Task.sleep(for: .milliseconds(700))
        #expect(input.delivered == [.awake, .asleep])
    }

    @Test
    func unavailableTopologyCannotOverridePowerNotification() async throws {
        let workspace = NotificationCenter(), application = NotificationCenter()
        let input = DisplayTopologyTestInput(displays: [1: false])
        let monitor = HostDisplayPowerMonitor(workspaceNotifications: workspace,
            applicationNotifications: application,
            readState: { try HostDisplayPowerMonitor.aggregate(Array(input.displays.values)) },
            readDisplayIDs: {
                guard input.topologyAvailable else { throw HostDisplayPowerMonitorError.noOnlineDisplays }
                return Set(input.displays.keys)
            }, reconciliationInterval: .milliseconds(10), onChange: { input.delivered.append($0) })
        monitor.start()
        defer { monitor.stop() }
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        input.displays[2] = false
        input.topologyAvailable = false
        application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await Task.sleep(for: .milliseconds(700))
        #expect(input.delivered == [.awake, .asleep])
        input.topologyAvailable = true
        application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await Task.sleep(for: .milliseconds(700))
        #expect(input.delivered == [.awake, .asleep, .awake])
    }

    private func drainNotifications() async {
        for _ in 0..<10 { await Task.yield() }
    }
}

@MainActor
private final class DisplayPowerTestInput {
    var current: HostDisplayPowerState = .awake
    var shouldFail = false
    var delivered: [HostDisplayPowerState] = []
}

@MainActor
private final class DisplayTopologyTestInput {
    var displays: [UInt32: Bool]
    var delivered: [HostDisplayPowerState] = []
    var topologyAvailable = true
    var swapDuringPowerRead = false
    init(displays: [UInt32: Bool]) { self.displays = displays }
}
