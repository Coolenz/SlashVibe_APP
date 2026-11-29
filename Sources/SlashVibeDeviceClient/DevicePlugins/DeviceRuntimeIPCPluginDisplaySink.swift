import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// IPC implementation of display-surface forwarding: activate/deactivate go through the `pluginDisplay.*` op, frame submission
/// enforces latest-wins admission -- at most 1 frame in flight + 1 latest candidate; a new frame displaces the older one among candidates
/// (plugin-link-v1 "Admission and throttling"; the pinning test is in
/// Tests/SlashVibeLogicTests/Device/PluginDisplay/DeviceRuntimeIPCPluginDisplaySinkTests.swift).
/// The IPC response of submitFrame returns only after the runtime-side bulk write completes, and its arrival serves as the
/// "in-flight finished" signal; stale discards are silent and produce no per-frame feedback.
public actor DeviceRuntimeIPCPluginDisplaySink: DevicePluginDisplaySinkPort {
    private let startSession: @Sendable () async throws -> Void
    private let submit: @Sendable (Data) async throws -> Void
    private let stopSession: @Sendable () async throws -> Void
    private let log: @Sendable (String) -> Void

    private var active = false
    private var inFlight = false
    private var candidate: Data?

    public init(
        transport: DeviceRuntimeIPCPluginDisplayTransport,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.init(
            startSession: { try await transport.startSession() },
            submitFrame: { jpeg in try await transport.submitFrame(jpeg: jpeg) },
            stopSession: { try await transport.stopSession() },
            log: log)
    }

    public init(
        startSession: @escaping @Sendable () async throws -> Void,
        submitFrame: @escaping @Sendable (Data) async throws -> Void,
        stopSession: @escaping @Sendable () async throws -> Void,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.startSession = startSession
        self.submit = submitFrame
        self.stopSession = stopSession
        self.log = log
    }

    public func activate(fps: Int) async -> DevicePluginDisplayActivation {
        // Re-authorization is serialized by the coordinator; reset once more here as a backstop so the previous session does not leak.
        if active {
            await releaseDeviceSession()
        }
        do {
            try await startSession()
            active = true
            inFlight = false
            candidate = nil
            return .active(fps: fps, parameters: .current)
        } catch {
            log("pluginDisplay activate failed: \(error)")
            return .deviceUnavailable
        }
    }

    public func deactivate() async {
        guard active else { return }
        await releaseDeviceSession()
    }

    public func submitFrame(jpeg: Data, from pluginID: String) async {
        guard active else { return }
        if inFlight {
            candidate = jpeg
            return
        }
        beginSubmit(jpeg: jpeg)
    }

    private func beginSubmit(jpeg: Data) {
        inFlight = true
        let submit = self.submit
        Task {
            do {
                try await submit(jpeg)
            } catch {
                // Candidate displacement is silent by design (latest-wins); a write-out throw is not -- without logging,
                // "all frames lost silently" cannot be told apart from the session's alive state.
                log("pluginDisplay submit failed: \(error)")
            }
            await self.inFlightFinished()
        }
    }

    private func inFlightFinished() {
        inFlight = false
        guard active, let next = candidate else {
            candidate = nil
            return
        }
        candidate = nil
        beginSubmit(jpeg: next)
    }

    private func releaseDeviceSession() async {
        candidate = nil
        active = false
        do {
            try await stopSession()
        } catch {
            log("pluginDisplay deactivate failed: \(error)")
        }
    }
}
