import Foundation

/// The result of a user action is returned to the device via address 1. `expectedGeneration` is the connection generation at which this action was received; writes are rejected after a generation change.
public protocol ScreenUserActionResultPort: Sendable {
    func sendUserActionResult(
        _ result: USBUserActionResult,
        expectedGeneration: EndpointBindingGeneration
    ) async throws
}
