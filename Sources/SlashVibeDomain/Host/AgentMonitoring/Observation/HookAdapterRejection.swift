import Foundation

/// Reason a provider adapter rejects a whole frame. The raw payload does not enter this type or diagnostics;
/// only the frameID and a readable reason are recorded, so the ingress layer can log them and drop the frame.
public struct HookAdapterRejection: Error, Equatable, Sendable {
    public let frameID: String
    public let reason: String

    public init(frameID: String, reason: String) {
        self.frameID = frameID
        self.reason = reason
    }
}
