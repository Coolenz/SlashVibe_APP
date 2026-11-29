import Foundation

/// Fixed spec needed to generate a hook command.
public struct HookCommandSpec: Sendable, Equatable {
    public let relayPath: String         // path of the relay binary deployed by `RelayBinaryDeployer`
    public let socketPath: String        // fixed socket path
    public let source: String            // "claude" | "codex"
    public let marker: String            // "# slashvibe-<provider>-managed"

    public init(relayPath: String, socketPath: String, source: String, marker: String) {
        self.relayPath = relayPath
        self.socketPath = socketPath
        self.source = source
        self.marker = marker
    }
}
