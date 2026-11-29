import Foundation

/// Other dictation results are sent back to the device via address 1. `expectedGeneration` is the connection generation when the candidate arrived; writes are rejected after a generation change.
public protocol ScreenOtherDictationResultPort: Sendable {
    func sendOtherDictationResult(
        _ result: USBOtherDictationResult,
        expectedGeneration: EndpointBindingGeneration
    ) async throws
}
