import Foundation

/// The backend origin is injected via Info.plist from Config/Environments/*.xcconfig.
/// Debug defaults to dev and Release defaults to QAS; a missing or invalid configuration is a build-contract error and does not fall back to another environment.
public enum BackendEndpointConfiguration {
    public static var defaultSpeechOrigin: String {
        requiredOrigin(infoKey: "SlashVibeSpeechOrigin")
    }

    public static var defaultAuthOrigin: String {
        requiredOrigin(infoKey: "SlashVibeAuthOrigin")
    }

    public static var defaultUserOrigin: String {
        requiredOrigin(infoKey: "SlashVibeUserOrigin")
    }

    /// Whether this build assembles the software update check: YES for the official build, NO for the open-source build (`build_app.sh --oss`).
    public static var softwareUpdateEnabled: Bool {
        do {
            return try resolvedFlag(softwareUpdateInfoKey, infoDictionary: Bundle.main.infoDictionary ?? [:])
        } catch {
            preconditionFailure("Invalid build configuration: \(error). Check SLASHVIBE_SOFTWARE_UPDATE in Config/*.xcconfig and the built Info.plist.")
        }
    }

    enum ConfigurationError: Error, Equatable {
        case missingOrigin(String)
        case invalidOrigin(String)
        case invalidFlag(String)
    }

    static let softwareUpdateInfoKey = "SlashVibeSoftwareUpdate"

    /// Only `YES` / `NO` are accepted: missing, unexpanded build variables or other values are build-contract errors.
    static func resolvedFlag(_ key: String, infoDictionary: [String: Any]) throws -> Bool {
        switch infoDictionary[key] as? String {
        case "YES": return true
        case "NO": return false
        default: throw ConfigurationError.invalidFlag(key)
        }
    }

    private static func requiredOrigin(infoKey: String) -> String {
        do {
            return try resolvedOrigin(infoKey: infoKey, infoDictionary: Bundle.main.infoDictionary ?? [:])
        } catch {
            preconditionFailure("Invalid backend configuration: \(error). Check Config/Environments/*.xcconfig and the built Info.plist.")
        }
    }

    /// Accepts only HTTP(S) origins; rejects unexpanded build variables, credentials and path/query/fragment,
    /// to prevent requests going to the wrong service after business paths are concatenated. Tests provide the dictionary explicitly and do not depend on the host bundle.
    static func resolvedOrigin(infoKey: String, infoDictionary: [String: Any]) throws -> String {
        guard let origin = infoDictionary[infoKey] as? String, !origin.isEmpty else {
            throw ConfigurationError.missingOrigin(infoKey)
        }
        guard !origin.contains("$("),
              origin.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let components = URLComponents(string: origin),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.path.isEmpty || components.path == "/",
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true,
              components.url != nil else {
            throw ConfigurationError.invalidOrigin(infoKey)
        }
        return origin
    }

    public enum Speech {
        public static let capabilitiesPath = "/v1/speech/capabilities"
        public static let sceneRulesPath = "/v1/speech/scene-rules"
        public static let websocketPath = "/v1/speech/ws"

        public static func capabilitiesURL(from origin: String) -> URL {
            url(from: origin, path: capabilitiesPath)
        }

        public static func sceneRulesURL(from origin: String) -> URL {
            url(from: origin, path: sceneRulesPath)
        }

        public static func websocketURL(fromHTTPOrigin origin: String) -> URL {
            url(from: wsOrigin(from: origin), path: websocketPath)
        }
    }

    public enum Auth {
        public static let refreshPath = "/v1/auth/refresh"
        /// Browser authorization page (provided directly by the backend or redirecting to the website login page); for the convention see docs/modules/Auth/browser-sign-in.md.
        public static let authorizePath = "/v1/auth/authorize"

        public static func authorizeURL(from origin: String) -> URL {
            url(from: origin, path: authorizePath)
        }

        public static func refreshURL(from origin: String) -> URL {
            url(from: origin, path: refreshPath)
        }
    }

    public enum User {
        public static let mePath = "/v1/user/me"

        public static func meURL(from origin: String) -> URL {
            url(from: origin, path: mePath)
        }

        /// The update manifest hangs under a separate `/v1/update` prefix (still on the user-api origin in deployment, with the gateway routing by prefix),
        /// for the server contract see slashvibe_server `apps/user-api/user.api` UpdateCheck.
        public static let updateCheckPath = "/v1/update/check"

        public static func updateCheckURL(from origin: String) -> URL {
            url(from: origin, path: updateCheckPath)
        }
    }

    private static func wsOrigin(from httpOrigin: String) -> String {
        guard var components = URLComponents(string: httpOrigin) else {
            preconditionFailure("Invalid backend HTTP origin: \(httpOrigin)")
        }
        switch components.scheme?.lowercased() {
        case "http":
            components.scheme = "ws"
        case "https":
            components.scheme = "wss"
        default:
            preconditionFailure("Backend HTTP origin must use http or https: \(httpOrigin)")
        }
        guard let wsOrigin = components.string else {
            preconditionFailure("Invalid backend HTTP origin: \(httpOrigin)")
        }
        return wsOrigin
    }

    private static func url(from origin: String, path: String) -> URL {
        var base = origin
        while base.hasSuffix("/") {
            base.removeLast()
        }
        let absolute = "\(base)\(path)"
        guard let url = URL(string: absolute) else {
            preconditionFailure("Invalid backend URL: \(absolute)")
        }
        return url
    }
}
