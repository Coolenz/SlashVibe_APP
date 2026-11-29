import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public protocol ScreenDebugControlLifecycle: Sendable {
    func start() async throws
    func stop() async
}

public actor ScreenDebugControlServer: ScreenDebugControlLifecycle {
    public typealias RequestHandler = @Sendable (ScreenDebugControlRequest) async -> ScreenDebugControlResponse
    private let server: ScreenFirmwareUpdateControlServer

    public init(
        socketURL: URL,
        lockURL: URL,
        handler: @escaping RequestHandler
    ) {
        server = ScreenFirmwareUpdateControlServer(
            configuration: .init(
                socketURL: socketURL,
                lockURL: lockURL,
                maximumRequestBytes: 4 * 1024,
                maximumConcurrentConnections: 2,
                readTimeout: 3,
                writeTimeout: 10
            ),
            requestProcessor: { data in
                let response: ScreenDebugControlResponse
                do {
                    response = await handler(try Self.decode(data))
                } catch {
                    response = ScreenDebugControlResponse(
                        id: nil,
                        ok: false,
                        error: ScreenDebugControlError(
                            code: "invalid_request",
                            message: error.localizedDescription
                        )
                    )
                }
                return (try? JSONEncoder().encode(response)) ?? Data()
            }
        )
    }

    public func start() async throws { try await server.start() }
    public func stop() async { await server.stop() }

    /// Raw byte passthrough entry: when the helper hosts the CLI socket, request bytes are forwarded as-is to the host App
    /// (decoding and field validation are done by the App-side existing handler); the response uses the host's reply.
    public init(
        socketURL: URL,
        lockURL: URL,
        requestProcessor: @escaping @Sendable (Data) async -> Data
    ) {
        server = ScreenFirmwareUpdateControlServer(
            configuration: .init(
                socketURL: socketURL,
                lockURL: lockURL,
                maximumRequestBytes: 4 * 1024,
                maximumConcurrentConnections: 2,
                readTimeout: 3,
                writeTimeout: 30
            ),
            requestProcessor: requestProcessor
        )
    }

    private nonisolated static func decode(_ data: Data) throws -> ScreenDebugControlRequest {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["version", "id", "command", "input", "shipping", "policy"]) else {
            throw ScreenDebugWireError.invalidRequest
        }
        return try JSONDecoder().decode(ScreenDebugControlRequest.self, from: data)
    }
}

private enum ScreenDebugWireError: Error, LocalizedError {
    case invalidRequest

    var errorDescription: String? { "Screen debug request is invalid." }
}
