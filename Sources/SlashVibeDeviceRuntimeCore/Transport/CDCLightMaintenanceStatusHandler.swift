import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// A one-at-a-time address 5 status query. Replies are matched on both operation + sequence, and late or mismatched
/// results are dropped. The validation rule for bridge status and ACK is the same as the query branch of MicFirmwareMaintenanceSession.command,
/// and the error routing is the same as its transportError.
final class CDCLightMaintenanceStatusHandler: @unchecked Sendable {
    private struct Pending {
        let request: USBMaintenanceRequest
        let response: CDCLightQueryResponse<MicFirmwareObservation>
        var statuses: [USBMaintenanceBridgeStatus] = []
    }

    private let lock = NSLock()
    private var pending: Pending?

    func begin(request: USBMaintenanceRequest) throws -> CDCLightQueryResponse<MicFirmwareObservation> {
        try lock.withLock {
            guard pending == nil else {
                throw MicFirmwareTransportError.unavailable("Another maintenance status query is active.")
            }
            let response = CDCLightQueryResponse<MicFirmwareObservation>()
            pending = Pending(request: request, response: response)
            return response
        }
    }

    func finish(_ request: USBMaintenanceRequest) {
        lock.withLock {
            if pending?.request.sequence == request.sequence, pending?.request.operation == request.operation {
                pending = nil
            }
        }
    }

    /// On session invalidation, finish the in-flight query; the caller is responsible for asynchronously resolving the return value.
    func invalidate() -> CDCLightQueryResponse<MicFirmwareObservation>? {
        lock.withLock {
            let response = pending?.response
            pending = nil
            return response
        }
    }

    /// Returns true when an in-flight query is hit; returns false on a miss (late, mismatched, or none in flight), and the frame continues through the original dispatch.
    func ingest(_ result: USBMaintenanceResult) async -> Bool {
        let snapshot: Pending? = lock.withLock {
            guard let current = pending, result.answers(current.request) else { return nil }
            return current
        }
        guard var matched = snapshot else { return false }

        switch result.detail {
        case .bridge(let status):
            guard status.nextOffset <= 0xFB000 else {
                finish(matched.request)
                await matched.response.resolve(.failure(MicFirmwareTransportError.unexpectedResponse("Bridge status offset is out of range.")))
                return true
            }
            // An ACK follows the bridge status, so stay in flight and wait for the terminal state.
            matched.statuses.append(status)
            lock.withLock {
                if pending?.request.sequence == matched.request.sequence { pending = matched }
            }
            return true
        case .acknowledgement(let argument, let acceptedLength):
            finish(matched.request)
            guard let status = matched.statuses.last,
                  argument == status.nextOffset, Int(acceptedLength) == matched.request.payload.count else {
                await matched.response.resolve(.failure(MicFirmwareTransportError.unexpectedResponse("Missing or inconsistent status / ACK.")))
                return true
            }
            await matched.response.resolve(.success(.init(
                state: status.state, detail: status.detail, nextOffset: Int(status.nextOffset),
                maximumChunkSize: Int(status.maximumChunkLength), revision: status.revision)))
            return true
        case .rejected(let code, let reason):
            finish(matched.request)
            await matched.response.resolve(.failure(Self.micFailure(code: code, reason: reason)))
            return true
        default:
            finish(matched.request)
            await matched.response.resolve(.failure(MicFirmwareTransportError.unexpectedResponse("Unexpected result for operation 0x\(String(matched.request.operation.rawValue, radix: 16)).")))
            return true
        }
    }

    /// The routing rule for device rejection is the same as MicFirmwareMaintenanceSession.transportError:
    /// a bridge timeout is a timeout, TX host not up / RX UART fault is unavailable, and the rest are explicit rejections.
    private static func micFailure(code: UInt32, reason: String) -> MicFirmwareTransportError {
        if code == USBMaintenanceESPError.timeout || reason.contains("tx ota response timeout")
            || reason.contains("RX response timeout") {
            return .timeout
        }
        let description = "\(USBMaintenanceESPError.name(code)): \(reason)"
        if reason.contains("RX UART send failed") || reason.contains("RX status queue or UART fault")
            || reason.contains("tx usb not ready") {
            return .unavailable(description)
        }
        return .deviceRejected(description)
    }
}
