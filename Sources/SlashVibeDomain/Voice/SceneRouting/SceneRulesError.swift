import Foundation

/// Remote scene rules fetch error (domain shape). The Infrastructure adapter translates auth/HTTP/parse errors into this type at the boundary.
/// Note: the public API of `SceneRulesSource.currentRules()` does not throw this error (it degrades to the bundled JSON);
/// this type is only for diagnostic logs and test assertions.
public enum SceneRulesError: LocalizedError, Sendable, Equatable {
    case server(code: String, message: String)   // server business error ({code, message})
    case invalidResponse                          // non-HTTP / JSON parse failure
    case bundleLoadFailed                          // bundled JSON load failure (broken build, fail-fast)

    public var errorDescription: String? {
        switch self {
        case .server(let code, let message):
            return "[\(code)] \(message)"
        case .invalidResponse:
            return "Scene rules returned an invalid response."
        case .bundleLoadFailed:
            return "Bundled scene rules JSON failed to load."
        }
    }
}
