import Foundation
import os
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceRuntimeCore

/// Pins for the plugin display session driver: frames are accepted only after entering streaming; wrap-up waits for in-flight writes before switching back to the dashboard page;
/// re-entry after a write failure or an unconfirmed wrap-up, and the rules for settling the display mode.
@Suite
struct PluginDisplaySessionRunnerTests {
    /// Call trace shared by the device and the bulk connection, used to check orderings such as "switch back to the dashboard page only after in-flight writes finish".
    final class Trace: @unchecked Sendable {
        private let lines = OSAllocatedUnfairLock(initialState: [String]())

        func append(_ line: String) {
            lines.withLock { $0.append(line) }
        }

        var recorded: [String] {
            lines.withLock { $0 }
        }
    }

    /// One-shot gate: `wait()` suspends until `open()`; `waitUntilHeld()` suspends until a call is parked on the gate.
    actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var heldWaiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !isOpen else { return }
            heldWaiters.forEach { $0.resume() }
            heldWaiters.removeAll()
            await withCheckedContinuation { waiters.append($0) }
        }

        func waitUntilHeld() async {
            guard !isOpen, waiters.isEmpty else { return }
            await withCheckedContinuation { heldWaiters.append($0) }
        }

        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    /// Stand-in for the address 2 display mode methods: by default switches and confirms faithfully, and results can be scheduled for upcoming requests.
    final class ModeDevice: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: State())
        private let trace: Trace
        /// When non-nil, each set is suspended here first.
        var setGate: Gate?

        private struct State {
            var mode = USBDisplayMode.agentMonitor
            var sets: [USBDisplayMode] = []
            var reads = 0
            var setOutcomes: [Result<USBDisplayMode, DisplayModeTransitionError>] = []
            var readOutcomes: [Result<USBDisplayMode, DisplayModeTransitionError>] = []
        }

        init(trace: Trace) {
            self.trace = trace
        }

        var sets: [USBDisplayMode] {
            state.withLock { $0.sets }
        }

        var reads: Int {
            state.withLock { $0.reads }
        }

        var mode: USBDisplayMode {
            state.withLock { $0.mode }
        }

        func answerNextSet(with outcome: Result<USBDisplayMode, DisplayModeTransitionError>) {
            state.withLock { $0.setOutcomes.append(outcome) }
        }

        func answerNextRead(with outcome: Result<USBDisplayMode, DisplayModeTransitionError>) {
            state.withLock { $0.readOutcomes.append(outcome) }
        }

        func set(_ target: USBDisplayMode) async throws -> USBDisplayMode {
            if let setGate { await setGate.wait() }
            let outcome = state.withLock { state -> Result<USBDisplayMode, DisplayModeTransitionError> in
                state.sets.append(target)
                if !state.setOutcomes.isEmpty { return state.setOutcomes.removeFirst() }
                state.mode = target
                return .success(target)
            }
            trace.append("set(\(target.rawValue))")
            return try outcome.get()
        }

        func read() async throws -> USBDisplayMode {
            let outcome = state.withLock { state -> Result<USBDisplayMode, DisplayModeTransitionError> in
                state.reads += 1
                if !state.readOutcomes.isEmpty { return state.readOutcomes.removeFirst() }
                return .success(state.mode)
            }
            trace.append("read")
            return try outcome.get()
        }
    }

    final class BulkConnection: PluginDisplayBulkConnection, @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (frames: [Data](), closed: false))
        private let trace: Trace
        var openError: PluginDisplayBulkError?
        var writeError: PluginDisplayBulkError?
        /// When non-nil, each write is suspended here first.
        var writeGate: Gate?

        init(trace: Trace) {
            self.trace = trace
        }

        func open() async throws {
            if let openError { throw openError }
        }

        func write(_ data: Data) async throws {
            if let writeGate { await writeGate.wait() }
            if let writeError {
                trace.append("write-failed")
                throw writeError
            }
            state.withLock { $0.frames.append(data) }
            trace.append("write-ended")
        }

        func close() async {
            state.withLock { $0.closed = true }
            trace.append("close")
        }

        var frames: [Data] {
            state.withLock { $0.frames }
        }

        var isClosed: Bool {
            state.withLock { $0.closed }
        }
    }

    final class PauseRecorder: @unchecked Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)

        func pause() async throws {
            count.withLock { $0 += 1 }
        }

        var recorded: Int {
            count.withLock { $0 }
        }
    }

    struct Rig {
        let trace: Trace
        let device: ModeDevice
        let bulk: BulkConnection
        let pauses: PauseRecorder
        let runner: PluginDisplaySessionRunner

        init(pauses: PauseRecorder = PauseRecorder()) {
            trace = Trace()
            device = ModeDevice(trace: trace)
            bulk = BulkConnection(trace: trace)
            self.pauses = pauses
            runner = PluginDisplaySessionRunner(
                readMode: { [device] in try await device.read() },
                setMode: { [device] in try await device.set($0) },
                bulkConnectionFactory: { [bulk] in bulk },
                pause: { _ in try await pauses.pause() })
        }
    }

    @Test
    func framesFlowOnlyWhileTheDeviceStreams() async throws {
        let rig = Rig()

        await #expect(throws: PluginDisplaySessionError.sessionInactive) {
            try await rig.runner.submitFrame(jpeg: Data([1]))
        }

        try await rig.runner.startSession()
        await #expect(throws: PluginDisplaySessionError.sessionInactive) {
            try await rig.runner.startSession()
        }
        try await rig.runner.submitFrame(jpeg: Data([1]))
        try await rig.runner.submitFrame(jpeg: Data([2]))
        await rig.runner.stopSession()
        await #expect(throws: PluginDisplaySessionError.sessionInactive) {
            try await rig.runner.submitFrame(jpeg: Data([3]))
        }

        // Enter streaming once, exit once; frame numbers increase within the session.
        #expect(rig.device.sets == [.streaming, .agentMonitor])
        #expect(rig.bulk.frames.map { Self.frameNumberField($0) } == [0x401, 0x402])
        #expect(rig.bulk.isClosed)
    }

    @Test
    func stopWaitsForTheInFlightFrameBeforeLeavingStreaming() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.bulk.writeGate = gate
        try await rig.runner.startSession()

        let frame = Task { try await rig.runner.submitFrame(jpeg: Data([1])) }
        await gate.waitUntilHeld()
        let stop = Task { await rig.runner.stopSession() }
        // Let the wrap-up start running first: it should stop waiting on in-flight writes.
        for _ in 0..<100 { await Task.yield() }
        await gate.open()
        try await frame.value
        await stop.value

        // A late full-screen image must not be written after the device has switched back to the dashboard page.
        #expect(rig.trace.recorded == ["set(streaming)", "write-ended", "close", "set(agent_monitor)"])
        #expect(rig.bulk.frames.count == 1)
    }

    @Test
    func aFailedWriteReentersStreamingBeforeTheNextFrame() async throws {
        let rig = Rig()
        try await rig.runner.startSession()
        rig.bulk.writeError = .writeFailed(1)
        await #expect(throws: PluginDisplaySessionError.bulk(.writeFailed(1))) {
            try await rig.runner.submitFrame(jpeg: Data([1]))
        }
        rig.bulk.writeError = nil

        try await rig.runner.submitFrame(jpeg: Data([2]))

        // Setting the same mode again does not clear a half frame: switch back to the dashboard page first, then enter streaming.
        #expect(rig.device.sets == [.streaming, .agentMonitor, .streaming])
        #expect(rig.bulk.frames.count == 1)
    }

    /// The not-ready rejection when leaving the dashboard page is not retried; after leaving is unconfirmed, the next frame write failure switches back first and then re-enters.
    @Test
    func unavailableExitIsNotRetriedAndForcesACleanEntryNextTime() async throws {
        let rig = Rig()
        try await rig.runner.startSession()
        rig.device.answerNextSet(with: .failure(.rejected(code: "unavailable")))

        await rig.runner.stopSession()

        #expect(rig.device.sets == [.streaming, .agentMonitor])
        #expect(rig.pauses.recorded == 0)
        await #expect(throws: PluginDisplaySessionError.sessionInactive) {
            try await rig.runner.submitFrame(jpeg: Data([1]))
        }

        try await rig.runner.startSession()

        #expect(rig.device.sets == [.streaming, .agentMonitor, .agentMonitor, .streaming])
    }

    /// The busy / unavailable rejections when entering streaming both back off and retry, failing only when attempts are used up.
    @Test(arguments: ["busy", "unavailable"])
    func transientEntryRejectionIsRetriedWithBackoff(code: String) async throws {
        let rig = Rig()
        rig.device.answerNextSet(with: .failure(.rejected(code: code)))
        rig.device.answerNextSet(with: .failure(.rejected(code: code)))

        try await rig.runner.startSession()

        #expect(rig.device.sets == [.streaming, .streaming, .streaming])
        #expect(rig.pauses.recorded == 2)
    }

    @Test
    func exhaustedUnavailableAnswersStillFailTheEntry() async throws {
        let rig = Rig()
        rig.device.answerNextSet(with: .failure(.rejected(code: "unavailable")))
        rig.device.answerNextSet(with: .failure(.rejected(code: "unavailable")))
        rig.device.answerNextSet(with: .failure(.rejected(code: "unavailable")))

        await #expect(throws: PluginDisplaySessionError.displayMode(.rejected(code: "unavailable"))) {
            try await rig.runner.startSession()
        }

        #expect(rig.device.sets == [.streaming, .streaming, .streaming])
        #expect(rig.pauses.recorded == 2)
    }


    @Test
    func anUncertainSetIsSettledByReadingTheModeBack() async throws {
        let alreadyThere = Rig()
        alreadyThere.device.answerNextSet(with: .failure(.unanswered))
        alreadyThere.device.answerNextRead(with: .success(.streaming))

        try await alreadyThere.runner.startSession()

        // Already at the target: counts as complete, and the write is not re-sent.
        #expect(alreadyThere.device.sets == [.streaming])
        #expect(alreadyThere.device.reads == 1)

        let elsewhere = Rig()
        elsewhere.device.answerNextSet(with: .failure(.rejected(code: "outcome_unknown")))
        elsewhere.device.answerNextRead(with: .success(.agentMonitor))

        await #expect(throws: PluginDisplaySessionError.displayMode(.rejected(code: "outcome_unknown"))) {
            try await elsewhere.runner.startSession()
        }
        #expect(elsewhere.device.sets == [.streaming])
    }

    @Test
    func aFrameOutsideTheVendorLimitsIsRejectedWithoutEndingTheSession() async throws {
        let rig = Rig()
        try await rig.runner.startSession()

        await #expect(throws: PluginDisplaySessionError.frameRejected(.jpegTooLarge(327_681))) {
            try await rig.runner.submitFrame(jpeg: Data(repeating: 0, count: 327_681))
        }
        try await rig.runner.submitFrame(jpeg: Data([1]))

        #expect(rig.bulk.frames.count == 1)
    }

    @Test
    func anUnopenableVendorInterfaceLeavesTheDisplayModeAlone() async throws {
        let rig = Rig()
        rig.bulk.openError = .deviceNotFound

        await #expect(throws: PluginDisplaySessionError.bulk(.deviceNotFound)) {
            try await rig.runner.startSession()
        }
        #expect(rig.device.sets.isEmpty)

        // Can be re-enabled once the interface is ready.
        rig.bulk.openError = nil
        try await rig.runner.startSession()
        #expect(rig.device.sets == [.streaming])
    }

    @Test
    func stopDuringStartReturnsTheDeviceOnceStreamingIsConfirmed() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.device.setGate = gate

        let start = Task { try await rig.runner.startSession() }
        await gate.waitUntilHeld()
        let stop = Task { await rig.runner.stopSession() }
        for _ in 0..<100 { await Task.yield() }
        await gate.open()

        await #expect(throws: PluginDisplaySessionError.sessionInactive) { try await start.value }
        await stop.value
        #expect(rig.device.sets == [.streaming, .agentMonitor])
        #expect(rig.bulk.isClosed)
    }

    /// 32-bit field at offset 12 in the header: the high 22 bits are the JPEG byte count, the low 10 bits are the frame number.
    private static func frameNumberField(_ frame: Data) -> UInt32 {
        let field = frame.dropFirst(12).prefix(4)
        return field.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    }
}
