import Foundation
import SlashVibeDomain

/// Capability discovery client (`GET /v1/speech/capabilities`), 15min TTL lazily loaded cache.
public actor SpeechCapabilitiesClient: SpeechCapabilitiesSource {
    private let endpoint: URL
    private let authenticatedSession: AuthenticatedURLSession
    private let ttl: Duration
    /// caps network budget (on cache miss): fails at the deadline, without waiting for the URLSession default timeout (about 60s).
    /// docs/modules/VoiceInput/capture-settlement.md"Timeout budget".
    private let fetchTimeout: Duration
    private var cache: (value: SpeechCapabilities, loadedAt: Date)?

    public init(
        endpoint: URL,
        authenticatedSession: AuthenticatedURLSession,
        ttl: Duration = .seconds(15 * 60),
        fetchTimeout: Duration = .seconds(3)
    ) {
        self.endpoint = endpoint
        self.authenticatedSession = authenticatedSession
        self.ttl = ttl
        self.fetchTimeout = fetchTimeout
    }

    public func load() async throws -> SpeechCapabilities {
        if let cache, cache.loadedAt.age < ttl {
            return cache.value
        }
        let value = try await fetch()
        cache = (value, Date())
        return value
    }

    /// Clears the cache; the next `load()` is forced to hit the network. Idempotent, does not trigger a fetch.
    public func invalidate() async {
        cache = nil
    }

    private func fetch() async throws -> SpeechCapabilities {
        var request = try await authenticatedSession.authorizedRequest(url: endpoint)
        // The auth request phase (which may include token refresh) does not count against the budget; the budget only covers the caps response round trip.
        request.timeoutInterval = TimeInterval(fetchTimeout.components.seconds)
        let (data, response) = try await authenticatedSession.data(for: request)

        guard (200..<300).contains(response.statusCode) else {
            if let errorBody = try? JSONDecoder().decode(ErrorResponseBody.self, from: data) {
                throw SpeechCapabilitiesError.server(code: errorBody.code, message: errorBody.message)
            }
            throw SpeechCapabilitiesError.invalidResponse
        }

        do {
            return try JSONDecoder().decode(CapabilitiesResponseBody.self, from: data).toDomain()
        } catch {
            throw SpeechCapabilitiesError.invalidResponse
        }
    }
}

private extension Date {
    var age: Duration {
        Duration.seconds(timeIntervalSinceNow.magnitude)
    }
}

private struct CapabilitiesResponseBody: Decodable {
    let asrProviders: [ASRProviderBody]
    let polishProviders: [PolishProviderBody]
    /// Optional: when the server has no scene templates configured, Go's nil slice is delivered as null (valid encoding = scene polish not supported)
    let polishScenes: [String]?
    /// Scene → array of style level rawValues; optional = the server has no style levels configured (the client treats it as the formal level only).
    /// Unknown level values are skipped (forward compatible with levels the server adds); when all values of a scene are unknown, that scene is formal only.
    let polishStyleLevels: [String: [String]]?
    let timeouts: TimeoutsBody

    func toDomain() -> SpeechCapabilities {
        SpeechCapabilities(
            asrProviders: asrProviders.map(\.toDomain),
            polishProviders: polishProviders.map(\.toDomain),
            polishScenes: polishScenes ?? [],
            polishStyleLevels: Self.decodeStyleLevels(polishStyleLevels),
            timeouts: timeouts.toDomain
        )
    }

    /// wire `[scene: [rawValue]]` → Domain `[scene: [StyleLevel]]`; unknown values are filtered and an empty matrix becomes nil
    /// (nil has the same semantics as "not broadcast by the server", so an empty dictionary is not taken as a valid capability surface).
    private static func decodeStyleLevels(_ raw: [String: [String]]?) -> [String: [StyleLevel]]? {
        guard let raw, !raw.isEmpty else { return nil }
        var out: [String: [StyleLevel]] = [:]
        for (scene, values) in raw {
            let levels = values.compactMap(StyleLevel.init(rawValue:))
            if !levels.isEmpty { out[scene] = levels }
        }
        return out.isEmpty ? nil : out
    }
}

private struct ASRProviderBody: Decodable {
    let name: String
    let models: [String]
    let languages: [String]
    let maxHotWords: Int
    let maxHotWordItemChars: Int
    let maxHotWordChars: Int
    let sampleRates: [Int]
    let maxSessionSeconds: Int

    var toDomain: ASRProviderCapability {
        ASRProviderCapability(
            name: name,
            models: models,
            languages: languages,
            maxHotWords: maxHotWords,
            maxHotWordItemChars: maxHotWordItemChars,
            maxHotWordChars: maxHotWordChars,
            sampleRates: sampleRates,
            maxSessionSeconds: maxSessionSeconds
        )
    }
}

private struct PolishProviderBody: Decodable {
    let name: String
    let models: [String]

    var toDomain: PolishProviderCapability {
        PolishProviderCapability(name: name, models: models)
    }
}

private struct TimeoutsBody: Decodable {
    let handshakeMs: Int
    let firstAudioMs: Int
    let audioIdleMs: Int
    let noSpeechMs: Int
    let maxSessionMs: Int
    let finalizeSettleMs: Int
    let polishMs: Int

    var toDomain: SpeechTimeouts {
        SpeechTimeouts(
            handshake: .milliseconds(handshakeMs),
            firstAudio: .milliseconds(firstAudioMs),
            audioIdle: .milliseconds(audioIdleMs),
            noSpeech: .milliseconds(noSpeechMs),
            maxSession: .milliseconds(maxSessionMs),
            finalizeSettle: .milliseconds(finalizeSettleMs),
            polish: .milliseconds(polishMs)
        )
    }
}

private struct ErrorResponseBody: Decodable {
    let code: String
    let message: String
}
