import Foundation
import SlashVibeDomain

/// One recognition path: a session factory + its accompanying capability source.
public struct SpeechEngineRoute: Sendable {
    public let starter: any SpeechSessionStarter
    public let capabilities: any SpeechCapabilitiesSource

    public init(starter: any SpeechSessionStarter, capabilities: any SpeechCapabilitiesSource) {
        self.starter = starter
        self.capabilities = capabilities
    }
}

/// Forwards between SlashVibe Cloud and the speech recognition plugin according to settings. Each `load` / `start` reads the settings fresh:
/// changing settings during recording does not affect a session already started, and takes effect for the next dictation.
public struct SpeechEngineRouter: SpeechSessionStarter, SpeechCapabilitiesSource {
    private let cloud: SpeechEngineRoute
    private let plugin: @Sendable (String) -> SpeechEngineRoute
    private let engine: @Sendable () -> SpeechEngine

    public init(
        cloud: SpeechEngineRoute,
        plugin: @escaping @Sendable (String) -> SpeechEngineRoute,
        engine: @escaping @Sendable () -> SpeechEngine
    ) {
        self.cloud = cloud
        self.plugin = plugin
        self.engine = engine
    }

    public func load() async throws -> SpeechCapabilities {
        try await currentRoute().capabilities.load()
    }

    public func invalidate() async {
        await cloud.capabilities.invalidate()
    }

    public func start(_ request: SpeechSessionRequest, handshakeTimeout: Duration) async throws -> any SpeechSessionClient {
        try await currentRoute().starter.start(request, handshakeTimeout: handshakeTimeout)
    }

    private func currentRoute() -> SpeechEngineRoute {
        switch engine() {
        case .slashVibeCloud: cloud
        case .plugin(let id): plugin(id)
        }
    }
}
