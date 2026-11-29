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
    public func uploadSoundAsset(slot: ScreenSoundSlot, pcm: Data, requestID: UInt32) async throws {
        try await transport.uploadSoundAsset(slot: slot, pcm: pcm, requestID: requestID)
    }
    public func clearSoundAsset(slot: ScreenSoundSlot, requestID: UInt32) async throws {
        try await transport.clearSoundAsset(slot: slot, requestID: requestID)
    }
}
