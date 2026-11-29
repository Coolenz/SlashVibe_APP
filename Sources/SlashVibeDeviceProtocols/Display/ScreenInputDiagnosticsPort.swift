import Foundation

/// Device input diagnostics: after receiving a request, firmware reports the input queue it has accepted; reported only on request, with no steady-state traffic.
/// Observations carry the connection generation and are subject to the endpoint gate together with inbound events.
public protocol ScreenInputDiagnosticsPort: Sendable {
    var inputDiagnostics: AsyncStream<ScreenDebugInputDiagnosticsObservation> { get }
    func requestInputDiagnostics() async throws
}
