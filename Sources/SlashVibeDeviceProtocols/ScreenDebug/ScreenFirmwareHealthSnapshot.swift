import Foundation

public struct ScreenFirmwareHealthSnapshot: Codable, Equatable, Sendable {
    public let bindingGeneration: EndpointBindingGeneration
    public let state: String
    public let pendingVerify: Bool
    public let runningPartition: String
    public let configuredPartition: String
    public let recoveryDetected: Bool?

    public init(bindingGeneration: EndpointBindingGeneration, state: String, pendingVerify: Bool,
                runningPartition: String, configuredPartition: String, recoveryDetected: Bool? = nil) {
        self.bindingGeneration = bindingGeneration
        self.state = state
        self.pendingVerify = pendingVerify
        self.runningPartition = runningPartition
        self.configuredPartition = configuredPartition
        self.recoveryDetected = recoveryDetected
    }

    public var isValid: Bool { state == "valid" && !pendingVerify }
}
