import Foundation
import SlashVibeDomain

/// Device Runtime IPC v1 channel and frame kind. Authority on byte semantics:
/// docs/modules/EmbeddedSystemIntegration/runtime/device-runtime-ipc-v1.md "Frame format".
public enum DeviceRuntimeIPCChannel: UInt8, Sendable, Equatable {
    case control = 0
    case events = 1
}

public enum DeviceRuntimeIPCKind: UInt8, Sendable, Equatable {
    /// control / events channel: the payload is a JSON envelope.
    case message = 0
}
