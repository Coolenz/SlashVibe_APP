import Foundation

public struct ScreenFirmwareMaintenanceTransferConfiguration: Sendable, Equatable {
    public let localPayloadCap: Int
    public let responseTimeout: Duration

    public init(
        localPayloadCap: Int = 512,
        responseTimeout: Duration = .seconds(15)
    ) {
        self.localPayloadCap = localPayloadCap
        self.responseTimeout = responseTimeout
    }
}
