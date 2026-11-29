import Foundation
import SlashVibeDomain

/// Remote scene rules store (`GET /v1/speech/scene-rules`), in-memory TTL + ETag/304 + bundled JSON fallback.
///
/// Two data sources (the same JSON format, so the source is obvious at a glance):
///   1. Remote rules (latest, can be updated independently of client releases)
///   2. Bundled JSON (ships with releases, offline fallback)
///
/// On cold start the bundled JSON is usable immediately; after sign-in succeeds (or a session already exists at startup) the remote is pulled to overwrite memory.
/// On remote failure the in-memory old value is kept (the first one is the bundled JSON).
/// Whole-function contract: `currentRules()` always returns a valid `SceneRules` and never throws.
public actor RemoteSceneRulesSource: SceneRulesSource {
    private let endpoint: URL
    private let authenticatedSession: AuthenticatedURLSession
    private let ttl: Duration
    private var memory: (value: SceneRules, etag: String, loadedAt: Date)?

    public init(
        endpoint: URL,
        authenticatedSession: AuthenticatedURLSession,
        bundleRules: SceneRules,
        ttl: Duration = .seconds(24 * 60 * 60)
    ) {
        self.endpoint = endpoint
        self.authenticatedSession = authenticatedSession
        self.ttl = ttl
        // The bundled JSON serves as the in-memory initial value, usable immediately on cold start; etag is empty (the first remote request carries no If-None-Match).
        self.memory = (bundleRules, "", Date())
    }

    public func currentRules() async -> SceneRules {
        if let memory, memory.loadedAt.age < ttl {
            return memory.value
        }
        if let memory {
            // TTL expired: refresh in the background, return the old value first without blocking the main path
            Task { await self.refresh() }
            return memory.value
        }
        // Should not be reached: init already injected the bundled JSON as the initial value. Defensive fallback.
        return SceneRules(
            recognizedApps: [], aiPatterns: [], emailPatterns: [], workImPatterns: [], personalChatPatterns: [], browserUrlReaders: []
        )
    }

    /// Force refresh (bypasses the TTL, pulls the remote immediately). Used by the "Refresh scene rules" button on the settings page.
    public func forceRefresh() async {
        await refresh()
    }

    private func refresh() async {
        do {
            var request = try await authenticatedSession.authorizedRequest(url: endpoint)
            if let memory, !memory.etag.isEmpty {
                request.setValue(memory.etag, forHTTPHeaderField: "If-None-Match")
            }
            let (data, response) = try await authenticatedSession.data(for: request)

            if response.statusCode == 304 {
                // Rules unchanged, reset the TTL
                if let memory {
                    self.memory = (memory.value, memory.etag, Date())
                }
                return
            }

            guard (200..<300).contains(response.statusCode) else {
                if let errorBody = try? JSONDecoder().decode(ErrorResponseBody.self, from: data) {
                    log(.server(code: errorBody.code, message: errorBody.message))
                } else {
                    log(.invalidResponse)
                }
                return
            }

            let body = try JSONDecoder().decode(SceneRulesResponseBody.self, from: data)
            let etag = response.value(forHTTPHeaderField: "ETag") ?? ""
            // version=0 = not configured on the server, does not overwrite the bundled fallback
            guard body.version != 0 else {
                log(.server(code: "EMPTY_RULES", message: "server returned version=0, keeping bundle rules"))
                return
            }
            self.memory = (body.toDomain(), etag, Date())
        } catch {
            log(.invalidResponse)
        }
    }

    private func log(_ error: SceneRulesError) {
        SlashVibeLog.log(
            "scene rules refresh failed: \(error.localizedDescription)",
            category: .voice,
            level: .warning
        )
    }
}

private extension Date {
    var age: Duration {
        Duration.seconds(timeIntervalSinceNow.magnitude)
    }
}

private struct SceneRulesResponseBody: Decodable {
    let version: Int
    let generatedAt: String?
    let rules: SceneRulesBody

    func toDomain() -> SceneRules {
        SceneRules(
            recognizedApps: rules.recognizedApps.map(\.toDomain),
            aiPatterns: rules.aiPatterns,
            emailPatterns: rules.emailPatterns,
            workImPatterns: rules.workImPatterns,
            personalChatPatterns: rules.personalChatPatterns,
            browserUrlReaders: rules.browserUrlReaders,
            aiContextRecipe: rules.aiContextRecipe?.toDomain ?? .defaults
        )
    }
}

private struct SceneRulesBody: Decodable {
    let recognizedApps: [RecognizedAppBody]
    let aiPatterns: [String]
    let emailPatterns: [String]
    let workImPatterns: [String]
    let personalChatPatterns: [String]
    let browserUrlReaders: [String]
    /// AX screen context quota for AI scenes. When the remote does not deliver it, falls back to the bundled default;
    /// the legacy leftover key nearbyContentRecipes remains ignored (Decodable naturally drops unknown keys).
    let aiContextRecipe: AIContextRecipeBody?
}

private struct AIContextRecipeBody: Decodable {
    let headCharacters: Int
    let tailCharacters: Int
    let historyHintCount: Int

    var toDomain: AIContextRecipe {
        AIContextRecipe(
            headCharacters: headCharacters,
            tailCharacters: tailCharacters,
            historyHintCount: historyHintCount
        )
    }
}

private struct RecognizedAppBody: Decodable {
    let appName: String
    let bundleIds: [String]
    let url: String?

    var toDomain: RecognizedApp {
        RecognizedApp(appName: appName, bundleIds: bundleIds, url: url?.isEmpty == true ? nil : url)
    }
}

private struct ErrorResponseBody: Decodable {
    let code: String
    let message: String
}
