public struct CDCSessionBinding: Hashable, Sendable {
    public let source: ObjectIdentifier
    public let sessionID: UInt64
    public let generation: UInt64

    public init(source: ObjectIdentifier, sessionID: UInt64, generation: UInt64) {
        self.source = source
        self.sessionID = sessionID
        self.generation = generation
    }
}

public struct CDCProjectionContext: Sendable {
    public let binding: CDCSessionBinding
    public let deviceInfo: ScreenDeviceInfo

    public init(binding: CDCSessionBinding, deviceInfo: ScreenDeviceInfo) {
        self.binding = binding
        self.deviceInfo = deviceInfo
    }
}
