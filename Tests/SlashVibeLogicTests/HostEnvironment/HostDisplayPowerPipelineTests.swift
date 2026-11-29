import AppKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceClient

@Suite
@MainActor
struct HostDisplayPowerPipelineTests {
    @Test
    func workspacePowerReachesTheRelayAndIsReplayedOnTheNewConnection() async throws {
        let workspace = NotificationCenter()
        let (states, connection) = AsyncStream.makeStream(
            of: ScreenConnectionState.self, bufferingPolicy: .bufferingNewest(16))
        var deliveries: [(HostDisplayPowerState, EndpointBindingGeneration)] = []
        let relay = DeviceRuntimeIPCHostStateRelay(connectionStates: states) { state, generation in
            deliveries.append((state, generation))
        }
        let monitor = HostDisplayPowerMonitor(workspaceNotifications: workspace,
            applicationNotifications: NotificationCenter(), readState: { .awake },
            onChange: relay.update)
        relay.start()
        monitor.start()
        defer { monitor.stop(); relay.stop(); connection.finish() }
        connection.yield(.init(phase: .ready, bindingGeneration: .init(rawValue: 1)))
        try await eventually { deliveries.count == 1 }
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try await eventually { deliveries.count == 2 }
        connection.yield(.disconnected)
        connection.yield(.init(phase: .ready, bindingGeneration: .init(rawValue: 2)))
        try await eventually { deliveries.count == 3 }
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await eventually { deliveries.count == 4 }
        #expect(deliveries.map(\.0) == [.awake, .asleep, .asleep, .awake])
        #expect(deliveries.map(\.1.rawValue) == [1, 1, 2, 2])
    }

    private func eventually(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Display state did not reach the isolated relay")
    }
}
