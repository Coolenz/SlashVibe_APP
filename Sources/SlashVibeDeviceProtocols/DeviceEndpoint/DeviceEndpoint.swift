public struct LogicalEndpointID: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: String

    public init(rawValue: String) {
        precondition(!rawValue.isEmpty, "LogicalEndpointID must not be empty")
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        guard !rawValue.isEmpty else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "LogicalEndpointID must not be empty"
            )
        }
        self.rawValue = rawValue
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct DeviceInstanceIdentity: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: String

    public init(rawValue: String) {
        precondition(!rawValue.isEmpty, "DeviceInstanceIdentity must not be empty")
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        guard !rawValue.isEmpty else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "DeviceInstanceIdentity must not be empty"
            )
        }
        self.rawValue = rawValue
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum EndpointRole: String, Hashable, Sendable, Codable {
    case screen
}

/// Nil role or instance identity is explicit unknown evidence.
public struct EndpointDescriptor: Hashable, Sendable, Codable {
    public let logicalEndpointID: LogicalEndpointID
    public let deviceInstanceIdentity: DeviceInstanceIdentity?
    public let role: EndpointRole?

    public init(
        logicalEndpointID: LogicalEndpointID,
        deviceInstanceIdentity: DeviceInstanceIdentity? = nil,
        role: EndpointRole? = nil
    ) {
        self.logicalEndpointID = logicalEndpointID
        self.deviceInstanceIdentity = deviceInstanceIdentity
        self.role = role
    }
}

/// Trust is a policy decision, independent from logical and physical identity.
/// A nil assessment means trust is unknown.
public enum EndpointTrustAssessment: String, Hashable, Sendable, Codable {
    case untrusted
    case localPhysical
    case paired
    case authenticated
    case revoked
}

public struct EndpointBindingGeneration: RawRepresentable, Hashable, Comparable, Sendable, Codable {
    public static let initial = EndpointBindingGeneration(rawValue: 0)

    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public func advanced() -> Self {
        precondition(rawValue < UInt64.max, "Endpoint binding generation exhausted")
        return EndpointBindingGeneration(rawValue: rawValue + 1)
    }
}

public enum DeviceEndpointStatus: String, Hashable, Sendable, Codable {
    case disconnected
    case connecting
    case ready
    case degraded
    case failed
}

public struct DeviceEndpointSnapshot: Hashable, Sendable, Codable {
    public let descriptor: EndpointDescriptor
    public let trust: EndpointTrustAssessment?
    public let bindingGeneration: EndpointBindingGeneration
    public let status: DeviceEndpointStatus

    public init(
        descriptor: EndpointDescriptor,
        trust: EndpointTrustAssessment? = nil,
        bindingGeneration: EndpointBindingGeneration = .initial,
        status: DeviceEndpointStatus = .disconnected
    ) {
        self.descriptor = descriptor
        self.trust = trust
        self.bindingGeneration = bindingGeneration
        self.status = status
    }
}

public struct DeviceEndpointRegistry: Sendable, Equatable {
    public private(set) var endpoints: [LogicalEndpointID: DeviceEndpointSnapshot]

    public init(endpoints: [LogicalEndpointID: DeviceEndpointSnapshot] = [:]) {
        for (endpointID, endpoint) in endpoints {
            precondition(
                endpoint.descriptor.logicalEndpointID == endpointID,
                "Endpoint snapshot must match its registry key"
            )
        }
        self.endpoints = endpoints
    }

    public subscript(endpointID: LogicalEndpointID) -> DeviceEndpointSnapshot? {
        endpoints[endpointID]
    }

    public mutating func update(_ endpoint: DeviceEndpointSnapshot) {
        endpoints[endpoint.descriptor.logicalEndpointID] = endpoint
    }
}
