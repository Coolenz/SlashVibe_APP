import Foundation

/// Default scene classification: contains hard matching in the order AI > email > work IM > private chat > Others (scene-routing.md "Scene determination").
/// The rule source changes from compile-time static data to `SceneRulesSource` (remote + bundled fallback), and classify is async.
public struct DefaultSceneClassifier: SceneClassifier {
    private let rulesProvider: any SceneRulesSource

    public init(rulesProvider: any SceneRulesSource) {
        self.rulesProvider = rulesProvider
    }

    public func classify(identity: AppIdentity) async -> SceneClassification {
        let rules = await rulesProvider.currentRules()
        let bundleId = identity.bundleId.lowercased()
        let url = identity.url?.lowercased()
        let appName = resolveAppName(rules: rules, bundleId: bundleId, url: url)

        if let match = matchAny(patterns: rules.aiPatterns, bundleId: bundleId, url: url) {
            return SceneClassification(scene: .ai, matchedBy: match.source, matchedPattern: match.pattern, appName: appName)
        }
        if let match = matchAny(patterns: rules.emailPatterns, bundleId: bundleId, url: url) {
            return SceneClassification(scene: .email, matchedBy: match.source, matchedPattern: match.pattern, appName: appName)
        }
        if let match = matchAny(patterns: rules.workImPatterns, bundleId: bundleId, url: url) {
            return SceneClassification(scene: .workIm, matchedBy: match.source, matchedPattern: match.pattern, appName: appName)
        }
        if let match = matchAny(patterns: rules.personalChatPatterns, bundleId: bundleId, url: url) {
            return SceneClassification(scene: .personalChat, matchedBy: match.source, matchedPattern: match.pattern, appName: appName)
        }
        return SceneClassification(scene: .other, matchedBy: .fallback, matchedPattern: nil, appName: appName)
    }

    /// Product name resolution: URL matching takes priority over Bundle matching — the in-browser page identity (Gmail)
    /// carries more context value for polish than the host browser (Google Chrome); with no URL, fall back to Bundle.
    private func resolveAppName(rules: SceneRules, bundleId: String, url: String?) -> String? {
        if let url {
            for app in rules.recognizedApps {
                if let appUrl = app.url?.lowercased(), !appUrl.isEmpty, url.contains(appUrl) {
                    return app.appName
                }
            }
        }
        guard !bundleId.isEmpty else { return nil }
        for app in rules.recognizedApps {
            if app.bundleIds.map({ $0.lowercased() }).contains(bundleId) {
                return app.appName
            }
        }
        return nil
    }

    private func matchAny(
        patterns: [String],
        bundleId: String,
        url: String?
    ) -> (source: SceneMatchOrigin, pattern: String)? {
        for pattern in patterns {
            // An empty pattern would match everything under contains semantics (including an empty bundleId), so the data layer must exclude it
            let p = pattern.trimmingCharacters(in: .whitespaces).lowercased()
            guard !p.isEmpty else { continue }
            if !bundleId.isEmpty, bundleId.contains(p) {
                return (.bundleId, pattern)
            }
            if let url, url.contains(p) {
                return (.url, pattern)
            }
        }
        return nil
    }
}
