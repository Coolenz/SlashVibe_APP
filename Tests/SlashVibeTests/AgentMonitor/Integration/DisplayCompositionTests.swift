import Foundation
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing
@testable import SlashVibeApp

/// The display side as the product assembles it (`DisplayComposition`), fed by the live hook lane and driving the real screen
/// firmware through the simulated device: an agent event reaches the device, the user answers it with the device's keys, and the
/// agent reads the answer.
///
/// Entry: the hook stdin Claude Code hands to its hook command, and the user's keys on the simulated device window.
/// Exit: what the device commits, and the JSON the relay prints for the agent.
///
/// The simulated device window is replaced by `SimulatedScreen`: what it does to the subject is hand over the rendering library,
/// render, and carry the keys. The rendering library is an in-process singleton: this suite is serialized, and no other test drives it.
@Suite(.serialized)
@MainActor
struct DisplayCompositionTests {

    @Test(.enabled(
        if: DeviceFirmwareRenderer.libraryIsReachable,
        "needs the firmware rendering library: run ./Scripts/firmware-screen/build_firmware_screen.sh"
    ))
    func theAgentReadsTheOptionTheUserChoseWithTheDeviceKeys() async throws {
        let renderer = try #require(
            DeviceFirmwareRenderer.shared,
            "the firmware rendering library did not load; the 'firmware preview unavailable' log line names the reason")
        let scenario = try await HookLaneScenario.start(jumpPort: RecordingJumpExecutor())
        // No real device: its ports are connected to nothing.
        let runtime = UnconnectedRuntimePort()
        let simulator = SimulatedDevice(renderer: renderer)
        let screen = SimulatedScreen(renderer: renderer, device: simulator)
        let display = DisplayComposition.make(
            monitor: scenario.lane.coordinator,
            deviceEndpointStore: DeviceEndpointStore(),
            runtimePort: runtime,
            inputDiagnostics: runtime,
            pluginInput: runtime,
            projectionPort: UnconnectedProjectionLink(),
            simulatedDevice: simulator,
            voiceCoordinator: IdleVoiceState())
        let deviceCommits = Arrivals(display.deviceEndpoint.commits)
        let deviceEvents = Arrivals(simulator.inboundEvents)
        // What the device-availability observer's stream says with a present simulated device and no real device: the simulated device is the endpoint.
        let endpoints = AsyncStream<DeviceServiceAvailabilityObserver.Endpoint?>.makeStream()
        try await withTeardown({
            screen.collapse()
            await display.displayCoordinator.stop()
            endpoints.continuation.finish()
            await scenario.stop()
        }) {
            // Started as the product starts it: the endpoint stream is connected, the display starts, the simulated device takes over, its window appears.
            display.deviceEndpoint.follow(endpoints.stream)
            display.displayCoordinator.start()
            endpoints.continuation.yield(.simulator)
            screen.show()

            try await scenario.openTurnAndStartTool(promptLine: 30, toolLine: 31)
            // Claude asks; this hook blocks until the answer comes back.
            let askingRelay = try await scenario.blockingRelay(line: 32, event: "PermissionRequest")

            // The question reaches the device — it commits a dashboard that carries it — and its list focuses the session.
            let listed = await eventuallyHolds("the device lists the question and focuses the session") {
                guard let card = Self.waitingCard(in: deviceCommits.values) else { return false }
                return await MainActor.run { screen.focusedTaskID == TaskCardInteractionIdentifiers.taskID(for: card.id) }
            }
            if !listed {
                let cards = Self.latestApplied(deviceCommits.values)?.taskBoard?.cards.map(\.id) ?? []
                Issue.record("the device committed \(deviceCommits.values.count) dashboards, the latest with cards \(cards); the firmware focuses task \(screen.focusedTaskID)")
            }
            try #require(listed)
            let questionSequence = try #require(Self.latestApplied(deviceCommits.values)).sequence

            // The user opens the session, moves off the question to the second option, ticks it, and swipes it in. That is the firmware's
            // gesture for a choice: Return ticks the option, right submits the ticked one (bridge.m replays the device's input functions).
            screen.tapJoystick(.right)
            let opened = await eventuallyHolds("the session's detail is on screen") {
                await MainActor.run { screen.isShowingDetail }
            }
            try #require(opened)
            let openedStill = await screen.waitUntilThePictureStandsStill()
            try #require(openedStill)
            // The firmware takes the tick and the swipe one after the other; only a change of question blocks keys in between.
            screen.tapJoystick(.down)
            screen.tapJoystick(.down)
            screen.clickConfirmKey()
            screen.tapJoystick(.right)

            // What the agent reads.
            let answer: HookRelayDriver.Output
            do {
                answer = try await askingRelay.finish()
            } catch {
                Issue.record("the keys on the device produced no answer for the agent; on-screen intents the device sent: \(Self.intents(in: deviceEvents.values)); firmware on detail: \(screen.isShowingDetail)")
                throw error
            }
            #expect(answer.exitStatus == 0, "relay stderr: \(String(decoding: answer.stderr, as: UTF8.self))")
            let updatedInput = try #require(answer.updatedToolInput)
            #expect(updatedInput["answers"] as? [String: String] == [HookLaneScenario.questionText: "Beta"])

            // The answered question leaves the device: it commits a later dashboard without a waiting question.
            let released = await eventuallyHolds("the answered question leaves the device") {
                guard let latest = Self.latestApplied(deviceCommits.values), latest.sequence > questionSequence else {
                    return false
                }
                return latest.taskBoard?.cards.contains { $0.interaction?.kind == .waiting } != true
            }
            try #require(released)
        }
    }

    // MARK: - Helpers

    /// The waiting card of the latest dashboard the device committed.
    nonisolated private static func waitingCard(in commits: [DisplayProjectionCommit]) -> TaskCardSnapshot? {
        latestApplied(commits)?.taskBoard?.cards.first { $0.interaction?.kind == .waiting }
    }

    nonisolated private static func latestApplied(_ commits: [DisplayProjectionCommit]) -> DisplaySnapshot? {
        for commit in commits.reversed() {
            if case .applied(_, let snapshot) = commit { return snapshot }
        }
        return nil
    }

    /// The on-screen intents the device sent upstream, for a failure message.
    nonisolated private static func intents(in events: [ScreenInboundObservation]) -> String {
        let described: [String] = events.compactMap { observation in
            guard case .semanticInteraction(let action) = observation.event else { return nil }
            return "\(action.kind)(task=\(action.taskID), waiting=\(action.waitingID), option=\(action.optionID), sequence=\(action.snapshotSequence))"
        }
        return described.isEmpty ? "none" : described.joined(separator: ", ")
    }
}
