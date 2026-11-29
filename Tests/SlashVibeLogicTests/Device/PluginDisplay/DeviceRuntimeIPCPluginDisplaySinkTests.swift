import Foundation
import SlashVibeDeviceClient
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing

// Pins for latest-wins admission (plugin-link-v1, "Admission and throttling": at most 1 frame in flight + 1 latest
// candidate; a new frame pushes the old frame out of the candidate slot; stale drops are silent).
@Suite
struct DeviceRuntimeIPCPluginDisplaySinkTests {
    actor SubmitGate {
        private var continuations: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { continuation in
                continuations.append(continuation)
            }
        }

        func open() {
            continuations.forEach { $0.resume() }
            continuations.removeAll()
        }
    }

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var submitted: [Data] = []
        private(set) var stopCount = 0
        private(set) var logs: [String] = []
        var startError: (any Error)?

        func recordSubmit(_ jpeg: Data) {
            lock.lock()
            submitted.append(jpeg)
            lock.unlock()
        }

        func recordStop() {
            lock.lock()
            stopCount += 1
            lock.unlock()
        }

        func recordLog(_ line: String) {
            lock.lock()
            logs.append(line)
            lock.unlock()
        }

        var submits: [Data] {
            lock.lock()
            defer { lock.unlock() }
            return submitted
        }

        var stops: Int {
            lock.lock()
            defer { lock.unlock() }
            return stopCount
        }

        var logLines: [String] {
            lock.lock()
            defer { lock.unlock() }
            return logs
        }
    }

    private func poll(until condition: @autoclosure () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    @Test
    func admissionKeepsOneInFlightAndLatestCandidate() async throws {
        let gate = SubmitGate()
        let recorder = Recorder()
        let sink = DeviceRuntimeIPCPluginDisplaySink(
            startSession: {},
            submitFrame: { jpeg in
                recorder.recordSubmit(jpeg)
                await gate.wait()
            },
            stopSession: { recorder.recordStop() })

        // The device does not negotiate frame rate: the activation result is the tier the host allows plus fixed frame parameters.
        #expect(await sink.activate(fps: 30) == .active(fps: 30, parameters: .current))

        let a = Data([0x01])
        let b = Data([0x02])
        let c = Data([0x03])
        await sink.submitFrame(jpeg: a, from: "plugin.a")
        await sink.submitFrame(jpeg: b, from: "plugin.a")
        await sink.submitFrame(jpeg: c, from: "plugin.a")

        #expect(await poll(until: recorder.submits.count == 1))
        // a is in flight: b is pushed out by the candidate, c is the latest candidate.
        #expect(recorder.submits == [a])

        await gate.open()
        #expect(await poll(until: recorder.submits.count == 2))
        #expect(recorder.submits == [a, c])

        await gate.open()
        await sink.deactivate()
        // After release, no new frames are accepted.
        await sink.submitFrame(jpeg: Data([0x04]), from: "plugin.a")
        try await Task.sleep(for: .milliseconds(50))
        #expect(recorder.submits == [a, c])
        #expect(recorder.stops == 1)
    }

    @Test
    func deactivateIsIdempotentAndFailedStartIsUnavailable() async throws {
        let recorder = Recorder()
        let sink = DeviceRuntimeIPCPluginDisplaySink(
            startSession: {},
            submitFrame: { jpeg in recorder.recordSubmit(jpeg) },
            stopSession: { recorder.recordStop() })

        await sink.deactivate()
        #expect(recorder.stops == 0)

        _ = await sink.activate(fps: 15)
        await sink.deactivate()
        await sink.deactivate()
        #expect(recorder.stops == 1)

        struct StartFailure: Error {}
        recorder.startError = StartFailure()
        let failing = DeviceRuntimeIPCPluginDisplaySink(
            startSession: {
                if let error = recorder.startError { throw error }
            },
            submitFrame: { _ in },
            stopSession: {})
        let activation = await failing.activate(fps: 30)
        #expect(activation == .deviceUnavailable)
    }

    @Test
    func submitFailureIsLoggedAndDoesNotBlockNextFrames() async throws {
        struct SubmitFailure: Error {}
        let recorder = Recorder()
        let sink = DeviceRuntimeIPCPluginDisplaySink(
            startSession: {},
            submitFrame: { _ in throw SubmitFailure() },
            stopSession: {},
            log: { line in recorder.recordLog(line) })

        _ = await sink.activate(fps: 30)
        await sink.submitFrame(jpeg: Data([0x01]), from: "plugin.a")
        #expect(await poll(until: !recorder.logLines.isEmpty))
        #expect(recorder.logLines.allSatisfy { $0.contains("pluginDisplay submit failed") })

        // A write failure does not reclaim the session: later frames still enter the channel (errors are still traced per frame).
        let logged = recorder.logLines.count
        await sink.submitFrame(jpeg: Data([0x02]), from: "plugin.a")
        #expect(await poll(until: recorder.logLines.count > logged))
    }
}
