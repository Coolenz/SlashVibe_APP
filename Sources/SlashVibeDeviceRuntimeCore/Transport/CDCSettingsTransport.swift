import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public struct CDCSettingsTransport: ScreenSettingsTransport, @unchecked Sendable {
    private let transport: CDCTransport

    public init(transport: CDCTransport) { self.transport = transport }
    public var settingsResponses: AsyncStream<ScreenSettingsResponse> { transport.settingsResponses }
    public var connectionStates: AsyncStream<ScreenConnectionState> { transport.connectionStates }
    public func sendSettingsCommand(_ command: ScreenSettingsCommand) async throws {
        try await transport.sendSettingsCommand(command)
    }
}
