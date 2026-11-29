import Foundation

/// statusLine is a single-command slot: on takeover the original command is chained, and on uninstall it is restored as-is.
/// The original config is encoded in a comment of the managed command, so install/restore needs only one atomic write of settings.json
/// and no extra backup file; the comment stores only the original statusLine config, with no login credentials.
public enum ClaudeStatusLineConfig {
    public enum ConfigError: Error, Equatable {
        case invalidSettings
        case unsupportedStatusLine
        case modifiedManagedCommand
    }

    private static let marker = "# slashvibe-claude-statusline-v1:"

    public static func install(existingData: Data?, relayPath: String, socketPath: String) throws -> Data {
        var root = try settings(existingData)
        let original = try originalStatusLine(in: root)
        var statusLine = original as? [String: Any] ?? [:]
        let originalCommand = statusLine["command"] as? String
        if let original, !(original is NSNull),
           (statusLine["type"] as? String != "command" || originalCommand == nil) {
            throw ConfigError.unsupportedStatusLine
        }

        let saved = try JSONSerialization.data(
            withJSONObject: ["original": original ?? NSNull()], options: [.sortedKeys]
        ).base64EncodedString()
        var command = "\(shellQuote(relayPath)) --source claude --socket-path \(shellQuote(socketPath)) --statusline"
        if let originalCommand {
            command += " --forward-command \(shellQuote(originalCommand))"
        }
        statusLine["type"] = "command"
        statusLine["command"] = "\(marker)\(saved)\n\(command)"
        root["statusLine"] = statusLine
        return try serialize(root)
    }

    public static func uninstall(existingData: Data?) throws -> Data? {
        var root = try settings(existingData)
        guard let statusLine = root["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String,
              command.hasPrefix(marker) else { return existingData }
        let original = try originalStatusLine(in: root)
        if let original, !(original is NSNull) {
            root["statusLine"] = original
        } else {
            root.removeValue(forKey: "statusLine")
        }
        return root.isEmpty ? nil : try serialize(root)
    }

    public static func isInstalled(existingData: Data?, relayPath: String, socketPath: String) -> Bool {
        guard let root = try? settings(existingData),
              let current = root["statusLine"] as? [String: Any],
              let command = current["command"] as? String,
              command.hasPrefix(marker),
              let expected = try? install(existingData: existingData, relayPath: relayPath, socketPath: socketPath),
              let expectedRoot = try? settings(expected),
              let expectedStatusLine = expectedRoot["statusLine"] as? [String: Any]
        else { return false }
        return NSDictionary(dictionary: current).isEqual(to: expectedStatusLine)
    }

    private static func originalStatusLine(in root: [String: Any]) throws -> Any? {
        guard let statusLine = root["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String else {
            return root["statusLine"]
        }
        guard command.hasPrefix(marker) else {
            // Do not wrap again when another tool has wrapped our command, to avoid recursion and duplicate delivery.
            guard !command.contains(marker) else { throw ConfigError.modifiedManagedCommand }
            return statusLine
        }
        guard let newline = command.firstIndex(of: "\n"),
              let data = Data(base64Encoded: String(command[command.index(command.startIndex, offsetBy: marker.count)..<newline])),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let original = saved["original"]
        else { throw ConfigError.modifiedManagedCommand }
        return original
    }

    private static func settings(_ data: Data?) throws -> [String: Any] {
        guard let data else { return [:] }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConfigError.invalidSettings
        }
        return root
    }

    private static func serialize(_ root: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    private static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
