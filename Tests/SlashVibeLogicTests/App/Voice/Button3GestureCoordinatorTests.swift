import Testing
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeApplication

@Suite
@MainActor
struct Button3GestureCoordinatorTests {
    @Test
    func singleClickWaitsAndOnlyFiresOnce() async throws {
        let clock = ManualSleepClock()
        var singles = 0
        var doubles = 0
        let gesture = Button3GestureCoordinator(clock: clock,
            singleClick: { singles += 1 }, doubleClick: { doubles += 1 })
        gesture.press(); gesture.press()
        gesture.release(); gesture.release()
        try await waitForSleep(clock)
        #expect(singles == 0)
        #expect(await clock.requestedDurations == [.milliseconds(350)])
        await clock.advanceAll()
        let deadline = ContinuousClock.now + .seconds(1)
        while singles == 0 {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
        #expect(doubles == 0)
    }

    @Test
    func doubleClickDoesNotCancelOrStopFirst() async throws {
        let clock = ManualSleepClock()
        var singles = 0
        var doubles = 0
        let gesture = Button3GestureCoordinator(clock: clock,
            singleClick: { singles += 1 }, doubleClick: { doubles += 1 })
        gesture.press(); gesture.release()
        try await waitForSleep(clock)
        gesture.press(); gesture.release(); gesture.release()
        await clock.advanceAll()
        await Task.yield()
        #expect(singles == 0)
        #expect(doubles == 1)
    }

    @Test
    func resetCancelsSingleAndLateRelease() async throws {
        let clock = ManualSleepClock()
        var singles = 0
        var doubles = 0
        let gesture = Button3GestureCoordinator(clock: clock,
            singleClick: { singles += 1 }, doubleClick: { doubles += 1 })
        gesture.press(); gesture.release()
        try await waitForSleep(clock)
        gesture.reset(); gesture.release()
        await clock.advanceAll()
        await Task.yield()
        #expect(singles == 0)
        #expect(doubles == 0)
    }

    private func waitForSleep(_ clock: ManualSleepClock) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while await clock.requestedDurations.isEmpty {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }
}
