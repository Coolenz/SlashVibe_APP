import Foundation
@testable import SlashVibeInfrastructure
import Testing

/// Unified tick engine (design/read-layer.md "A6 Unified Read Layer"): lifecycle semantics of activation/deactivation/terminal state.
@Suite struct AgentReadTickEngineTests {

    @Test
    func operationFiresOnCadenceSuspendHaltsAndShutdownIsTerminal() async {
        // Real-clock smoke: a short-cadence registration fires at least twice; after deactivate the wakeups stop and the registration is kept,
        // keeps firing after re-activate; after shutdown, wake-ups are permanently halted.
        let engine = AgentReadTickEngine()
        let counter = FireCounter()
        engine.register(id: "fast", interval: 0.2) {
            await counter.increment()
        }

        engine.activate()
        #expect(await counter.waitFor(atLeast: 2, timeout: 5))

        await engine.deactivate()
        let frozen = await counter.value
        try? await Task.sleep(for: .milliseconds(500))
        #expect(await counter.value == frozen)   // wakeups stopped

        engine.activate()
        #expect(await counter.waitFor(atLeast: frozen + 1, timeout: 5))

        await engine.shutdown()
        // After a terminal state wakeups stay stopped (the revival path activate was changed to preconditionFailure; an in-process
        // crash cannot be tested and is guarded by the crash surface).
        let stopped = await counter.value
        try? await Task.sleep(for: .milliseconds(400))
        #expect(await counter.value == stopped)
        #expect(engine.activeRegistrations.count == 1)   // the registration table can still be queried (diagnostics)
    }

    actor FireCounter {
        private(set) var value = 0
        func increment() {
            value += 1
        }

        func waitFor(atLeast target: Int, timeout: TimeInterval) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if value >= target { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return value >= target
        }
    }
}
