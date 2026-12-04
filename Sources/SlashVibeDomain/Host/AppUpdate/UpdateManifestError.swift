import Foundation

/// Classification of check failures. None of the four kinds obtained a normal conclusion from the server, and all allow a recheck:
/// a 4xx may also be a mid-deployment state of "gateway has a route, service not yet online", and a recheck recovers.
/// errorDescription is user-facing failure copy (shown in red) and must carry locatable detail.
public enum UpdateManifestError: Error, Sendable, Equatable, LocalizedError {
    case offline                     // local network unreachable
    case requestFailed(String)       // transport-layer failure (timeout/interruption)
    case serverRejected(Int)         // HTTP non-2xx
    case malformedResponse(String)   // response parse failure

    public var errorDescription: String? {
        switch self {
        case .offline: return "Network appears offline; check the connection and retry."
        case .requestFailed(let detail): return "Update check failed in transit: \(detail)"
        case .serverRejected(let statusCode): return "Update service rejected the request (HTTP \(statusCode)); retry later."
        case .malformedResponse(let detail): return "Update service returned a malformed response: \(detail)"
        }
    }
}
