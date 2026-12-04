import Foundation

public struct UserFacingMessage: Equatable, Sendable, Hashable {
    public let key: String
    public let arguments: [String]

    public init(key: String, arguments: [String] = []) {
        self.key = key
        self.arguments = arguments
    }

    public static func key(_ key: String) -> UserFacingMessage {
        UserFacingMessage(key: key)
    }
}
