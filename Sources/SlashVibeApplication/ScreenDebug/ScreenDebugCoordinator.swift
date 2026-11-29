import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor ScreenDebugCoordinator {
    private let port: any ScreenDebugCommandPort

    private let shipping: @Sendable (TXShippingCommand) async throws -> TXShippingStatus

    public init(port: any ScreenDebugCommandPort,
                shipping: @escaping @Sendable (TXShippingCommand) async throws -> TXShippingStatus) {
        self.port = port
        self.shipping = shipping
    }

    public func handle(_ request: ScreenDebugControlRequest) async -> ScreenDebugControlResponse {
        guard request.version == ScreenDebugControlRequest.currentVersion else {
            return failure(request.id, code: "unsupported_version", message: "Unsupported Screen debug version.")
        }
        do {
            guard (request.command == .input) == (request.input != nil),
                  (request.command == .shipping) == (request.shipping != nil) else {
                return failure(request.id, code: "invalid_request", message: "Command payload does not match the requested operation.")
            }
            switch request.command {
            case .input:
                try await port.sendDebugInput(request.input!)
                return ScreenDebugControlResponse(id: request.id, ok: true)
            case .health:
                return .init(id: request.id, ok: true, firmwareHealth: try await port.queryRunningFirmwareHealth())
            case .version:
                return .init(id: request.id, ok: true, firmwareVersion: try await port.queryRunningFirmwareVersion())
            case .shipping:
                return .init(id: request.id, ok: true, shipping: try await shipping(request.shipping!))
            case .inspect:
                return ScreenDebugControlResponse(
                    id: request.id,
                    ok: true,
                    inspection: try await port.inspectScreenDebug()
                )
            }
        } catch let error as TXShippingError {
            return failure(request.id, code: "shipping_failed", message: error.localizedDescription)
        } catch let error as ScreenDebugCommandError {
            return failure(request.id, code: Self.code(for: error), message: error.localizedDescription)
        } catch {
            return failure(request.id, code: "debug_failed", message: error.localizedDescription)
        }
    }

    private func failure(_ id: UUID?, code: String, message: String) -> ScreenDebugControlResponse {
        ScreenDebugControlResponse(
            id: id,
            ok: false,
            error: ScreenDebugControlError(code: code, message: message)
        )
    }

    private static func code(for error: ScreenDebugCommandError) -> String {
        switch error {
        case .runtimeSuspended: "runtime_suspended"
        case .unsupportedCapability: "unsupported_capability"
        case .unavailable: "unavailable"
        case .failed: "debug_failed"
        }
    }
}
