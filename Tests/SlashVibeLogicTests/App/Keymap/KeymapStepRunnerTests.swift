import Foundation
import Testing
@testable import SlashVibeApplication

@Suite
@MainActor
struct KeymapStepRunnerTests {
    /// Record the steps executed; `.wait` is replaced by a gate released by the test instead of a real wait.
    @MainActor
    private final class Recorder {
        var performed: [KeymapStep] = []
        var logs: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        var gateReached: CheckedContinuation<Void, Never>?

        func perform(_ step: KeymapStep) async -> String? {
            performed.append(step)
            switch step {
            case .wait:
                await withCheckedContinuation { continuation in
                    gate = continuation
                    gateReached?.resume()
                    gateReached = nil
                }
                return nil
            case .text("fail"):
                return "failed"
            default:
                return nil
            }
        }

        func waitForGate() async {
            if gate != nil { return }
            await withCheckedContinuation { gateReached = $0 }
        }

        func openGate() {
            gate?.resume()
            gate = nil
        }
    }

    /// Runs in order; a failed step stops it and later steps do not run.
    @Test
    func runsStepsInOrderAndStopsAtFailure() async {
        let recorder = Recorder()
        let runner = KeymapStepRunner(perform: { await recorder.perform($0) })
        await runner.run([.text("a"), .openApp("com.example"), .text("b")]).value
        #expect(recorder.performed == [.text("a"), .openApp("com.example"), .text("b")])

        let failing = Recorder()
        let failingRunner = KeymapStepRunner(perform: { await failing.perform($0) })
        await failingRunner.run([.text("a"), .text("fail"), .text("b")]).value
        #expect(failing.performed == [.text("a"), .text("fail")])
    }

    @Test
    func newChainCancelsOldOneAndRunsAfterIt() async {
        let recorder = Recorder()
        let runner = KeymapStepRunner(perform: { await recorder.perform($0) }) { recorder.logs.append($0) }
        let first = runner.run([.text("a"), .wait(10), .text("old")])
        await recorder.waitForGate()
        let second = runner.run([.text("new")])
        // While the old sequence is stuck waiting, the new sequence must not run first.
        await Task.yield()
        #expect(recorder.performed == [.text("a"), .wait(10)])
        recorder.openGate()
        await first.value
        await second.value
        #expect(recorder.performed == [.text("a"), .wait(10), .text("new")])
        #expect(recorder.logs == ["keymap steps superseded before step 3/3"])
    }
}
