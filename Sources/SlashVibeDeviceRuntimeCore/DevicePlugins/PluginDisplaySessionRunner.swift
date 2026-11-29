import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Runtime driver of the plugin display session: on activation it puts the device into streaming, then writes full-screen images serially via Vendor bulk,
/// and at teardown it switches the device back to the dashboard page. The device does not negotiate frame rate and does not ACK per frame; the host controls the frame rate by dropping excess frames.
public actor PluginDisplaySessionRunner: PluginDisplaySessionLifecycle {
    private enum Phase {
        case idle
        case starting
        case streaming
        case stopping
    }

    private let readMode: @Sendable () async throws -> USBDisplayMode
    private let setMode: @Sendable (USBDisplayMode) async throws -> USBDisplayMode
    private let bulkConnectionFactory: @Sendable () -> any PluginDisplayBulkConnection
    private let log: @Sendable (String, LogLevel) -> Void
    private let pause: @Sendable (Duration) async throws -> Void

    private var phase = Phase.idle
    private var bulk: (any PluginDisplayBulkConnection)?
    private var frameNumber: UInt32 = 0
    /// A half-written frame may remain on the device. Setting the same mode again does not clear the half frame; only switching back to the dashboard page first
    /// and then entering works, so whenever this is possible, switch back before entering streaming.
    private var partialFramePossible = false
    private var stopPending = false
    private var inFlightSubmits = 0
    private var submitsDrained: CheckedContinuation<Void, Never>?

    init(
        readMode: @escaping @Sendable () async throws -> USBDisplayMode,
        setMode: @escaping @Sendable (USBDisplayMode) async throws -> USBDisplayMode,
        bulkConnectionFactory: @escaping @Sendable () -> any PluginDisplayBulkConnection,
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in },
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.readMode = readMode
        self.setMode = setMode
        self.bulkConnectionFactory = bulkConnectionFactory
        self.log = log
        self.pause = pause
    }

    public func startSession() async throws {
        guard case .idle = phase else { throw PluginDisplaySessionError.sessionInactive }
        phase = .starting
        stopPending = false
        // Open the Vendor interface first, then put the device into streaming: when the interface cannot be opened, the device does not stay on a stream with no frame source.
        let connection = bulkConnectionFactory()
        do {
            try await connection.open()
        } catch let error as PluginDisplayBulkError {
            phase = .idle
            throw PluginDisplaySessionError.bulk(error)
        }
        do {
            try await enterStreaming()
        } catch {
            await connection.close()
            phase = .idle
            throw error
        }
        bulk = connection
        frameNumber = 0
        phase = .streaming
        log("pluginDisplay streaming entered", .notice)
        // A teardown request arrived during activation: the device has already entered streaming, so switch it back now.
        if stopPending {
            await stopSession()
            throw PluginDisplaySessionError.sessionInactive
        }
    }

    public func submitFrame(jpeg: Data) async throws {
        guard case .streaming = phase, let bulk else { throw PluginDisplaySessionError.sessionInactive }
        inFlightSubmits += 1
        defer {
            inFlightSubmits -= 1
            if inFlightSubmits == 0 {
                submitsDrained?.resume()
                submitsDrained = nil
            }
        }
        let frame: Data
        do {
            frameNumber &+= 1
            frame = try USBDisplayStreamFrame.encode(jpeg: jpeg, frameNumber: frameNumber)
        } catch let error as USBDisplayStreamFrame.EncodeError {
            throw PluginDisplaySessionError.frameRejected(error)
        }
        if partialFramePossible {
            try await enterStreaming()
        }
        do {
            try await bulk.write(frame)
        } catch let error as PluginDisplayBulkError {
            // The half frame from a failed write stays on the device. When the next frame arrives, switch back first and then enter; with no later frame, teardown switches back.
            partialFramePossible = true
            log("pluginDisplay frame write failed: \(error)", .error)
            throw PluginDisplaySessionError.bulk(error)
        }
    }

    public func stopSession() async {
        switch phase {
        case .idle, .stopping:
            return
        case .starting:
            stopPending = true
            return
        case .streaming:
            break
        }
        // First reject new frames, then wait for in-flight frames to finish writing: a full-screen image must not be written after the device has switched back to the dashboard page.
        phase = .stopping
        if inFlightSubmits > 0 {
            await withCheckedContinuation { submitsDrained = $0 }
        }
        let connection = bulk
        bulk = nil
        await connection?.close()
        do {
            try await settle(.agentMonitor)
            partialFramePossible = false
            log("pluginDisplay streaming left", .notice)
        } catch {
            partialFramePossible = true
            log("pluginDisplay streaming left without the agent monitor confirmed: \(error)", .error)
        }
        phase = .idle
    }

    /// Put the device into streaming and obtain confirmation.
    private func enterStreaming() async throws {
        do {
            if partialFramePossible {
                try await settle(.agentMonitor)
            }
            try await settle(.streaming)
        } catch let error as DisplayModeTransitionError {
            throw PluginDisplaySessionError.displayMode(error)
        }
        partialFramePossible = false
    }

    private func settle(_ target: USBDisplayMode) async throws {
        try await DisplayModeTransition.settle(target, set: setMode, read: readMode, pause: pause)
    }
}
