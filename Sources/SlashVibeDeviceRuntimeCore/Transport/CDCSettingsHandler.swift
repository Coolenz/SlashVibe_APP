import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Screen settings requests and replies travel as control messages at address 2; replies are decoded here and sent to the response stream.
/// Firmware: `components/sv_hostlink/src/control/runtime/ctl1_settings.c`.
final class CDCSettingsHandler: @unchecked Sendable {
    /// A read is a single short action; a write leaves queueing and transport margin on top of the device's 3000 ms action deadline.
    private static let readTimeout: Duration = .milliseconds(1_500)
    private static let applyTimeout: Duration = .seconds(4)

    /// Subscribe to the settings response stream: each call returns a new independent stream (cancelling the consuming task ends only its own
    /// subscription, and the coordinator re-subscribes every stop → start round). A response is a transient signal paired with a request,
    /// with no snapshot replay — late responses are rejected by the consumer per pendingRequest.
    func makeResponsesStream() -> AsyncStream<ScreenSettingsResponse> {
        lock.lock()
        defer { lock.unlock() }
        return fanout.subscribeLocked(replay: [], bufferingPolicy: .bufferingNewest(16))
    }

    private let lock = NSLock()
    private let fanout: StreamFanout<ScreenSettingsResponse>
    /// The device snapshot most recently read successfully. Used only to fill the required snapshot fields of an error reply;
    /// the authoritative value stays on the device, and the coordinator decides by state whether to adopt it.
    private var lastSnapshot: ScreenSettingsSnapshot?

    init() {
        self.fanout = StreamFanout(lock: lock)
    }

    func send(
        _ command: ScreenSettingsCommand,
        using control: CDCControlMessageClient,
        writer: CDCControlMessageClient.FrameWriter? = nil
    ) async throws {
        switch command.kind {
        case .getSnapshot:
            let snapshot = try await readSnapshot(using: control, writer: writer)
            publish(Self.response(
                snapshot: snapshot,
                requestID: command.requestID,
                kind: .snapshot,
                status: .ok,
                detail: 0
            ))
        case .applyPatch:
            let isSpeakerVolume = command.speakerVolumeBasisPoints != nil
            let allowsCachedReadback = !isSpeakerVolume && writer == nil
            let fields: [String: PluginLinkJSON]
            do {
                fields = try await control.request(
                    USBScreenSettingsControl.apply,
                    args: USBScreenSettingsControl.args(for: command),
                    timeout: Self.applyTimeout,
                    writer: writer
                )
            } catch CDCControlMessageError.device(let failure) {
                let status = USBScreenSettingsControl.status(forDeviceCode: failure.code)
                // A stale revision is the only volume failure that needs a fresh snapshot for the next write.
                // Other device errors still surface their real status without triggering an extra readback.
                if isSpeakerVolume, status != .revisionConflict {
                    let fallback = lock.withLock { lastSnapshot } ?? ScreenSettingsSnapshot(revision: 0, values: .wireDefaults)
                    publish(Self.response(
                        snapshot: fallback,
                        requestID: command.requestID,
                        kind: .patchResult,
                        status: status,
                        detail: failure.revision ?? 0
                    ))
                    return
                }
                let snapshot = try await reconciledSnapshot(
                    using: control, writer: writer, allowCached: allowsCachedReadback)
                publish(Self.response(
                    snapshot: snapshot,
                    requestID: command.requestID,
                    kind: .patchResult,
                    status: status,
                    detail: failure.revision ?? 0
                ))
                return
            } catch CDCControlMessageError.timeout {
                if isSpeakerVolume { throw CDCTransportError.reliableTimeout }
                // The write may already have taken effect: read back first, then hand to the coordinator as result-unknown, to avoid blind replay.
                do {
                    let snapshot = try await reconciledSnapshot(
                        using: control, writer: writer, allowCached: allowsCachedReadback)
                    publish(Self.response(
                        snapshot: snapshot,
                        requestID: command.requestID,
                        kind: .patchResult,
                        status: .applyFailed,
                        detail: 0
                    ))
                } catch {
                    throw Self.transportError(error)
                }
                return
            } catch {
                throw Self.transportError(error)
            }
            do {
                let response = try USBScreenSettingsControl.response(
                    fields: fields,
                    requestID: command.requestID,
                    kind: .patchResult
                )
                remember(response.authoritativeSnapshot)
                publish(response)
            } catch {
                throw Self.transportError(error)
            }
        }
    }

    private func readSnapshot(
        using control: CDCControlMessageClient,
        writer: CDCControlMessageClient.FrameWriter?
    ) async throws -> ScreenSettingsSnapshot {
        let fields: [String: PluginLinkJSON]
        do {
            fields = try await control.request(USBScreenSettingsControl.read, timeout: Self.readTimeout, writer: writer)
        } catch {
            throw Self.transportError(error)
        }
        do {
            let response = try USBScreenSettingsControl.response(
                fields: fields,
                requestID: 0,
                kind: .snapshot
            )
            remember(response.authoritativeSnapshot)
            return response.authoritativeSnapshot
        } catch {
            throw Self.transportError(error)
        }
    }

    /// Read back the current settings after a write is rejected by the device. The device writes the new value only into the authoritative snapshot; for both conflicts and failures, read first,
    /// and the coordinator then merges the user's draft by state. When the read fails, keep the snapshot from the most recent successful read.
    private func reconciledSnapshot(
        using control: CDCControlMessageClient,
        writer: CDCControlMessageClient.FrameWriter?,
        allowCached: Bool
    ) async throws -> ScreenSettingsSnapshot {
        do {
            return try await readSnapshot(using: control, writer: writer)
        } catch {
            guard allowCached, let lastSnapshot = lock.withLock({ lastSnapshot }) else { throw error }
            return lastSnapshot
        }
    }

    private func remember(_ snapshot: ScreenSettingsSnapshot) {
        lock.withLock { lastSnapshot = snapshot }
    }

    func publish(_ response: ScreenSettingsResponse) {
        lock.lock()
        defer { lock.unlock() }
        fanout.publishLocked(response)
    }

    private static func response(
        snapshot: ScreenSettingsSnapshot,
        requestID: UInt32,
        kind: ScreenSettingsResponseKind,
        status: ScreenSettingsStatus,
        detail: UInt32
    ) -> ScreenSettingsResponse {
        ScreenSettingsResponse(
            kind: kind,
            status: status,
            requestID: requestID,
            authoritativeSnapshot: snapshot,
            fieldMask: .known,
            detail: detail
        )
    }

    private static func transportError(_ error: Error) -> any Error {
        if let error = error as? CDCTransportError { return error }
        if error is USBScreenSettingsControlError { return CDCTransportError.invalidControlPayload }
        guard let error = error as? CDCControlMessageError else { return error }
        switch error {
        case .timeout:
            return CDCTransportError.reliableTimeout
        case .disconnected, .helloRequired:
            return CDCTransportError.notConnected
        case .device, .malformed:
            return CDCTransportError.invalidControlPayload
        }
    }

    deinit {
        lock.lock()
        defer { lock.unlock() }
        fanout.finishAllLocked()
    }
}
