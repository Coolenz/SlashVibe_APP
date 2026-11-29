import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Data integrity of the bundled scene rules JSON (`scene-rules.json` bundle resource lock).
/// Replaces the deleted `SceneRuleCatalogTests` (compile-time Swift static data was changed to a bundled JSON).
@Suite
struct BundledSceneRulesTests {
    /// Bundled rules load through `BundleSceneRulesLoader` (fail-fast: missing bundle = broken build).
    private let rules = BundleSceneRulesLoader.load(bundle: .main)

    @Test
    func chatGPTDomainsResolveToProductRatherThanBrowser() async {
        let classifier = DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider(rules: rules))
        for url in ["https://chatgpt.com/c/example", "https://chat.openai.com/c/example"] {
            let result = await classifier.classify(identity: AppIdentity(bundleId: "com.google.Chrome", url: url))
            #expect(result.scene == .ai)
            #expect(result.appName == "ChatGPT")
            #expect(result.matchedBy == .url)
        }
    }

    /// The two AI bundle IDs confirmed by the fixture must be in aiPatterns (scene-routing.md "Scene determination").
    @Test
    func aiPatternsIncludeFixtureBundleIds() {
        #expect(rules.aiPatterns.contains("com.openai.codex"))
        #expect(rules.aiPatterns.contains("dev.zcode.app"))
    }

    /// Drift invariant: the bundled JSON's aiContextRecipe must have the same value as the compile-time default —
    /// when the remote does not deliver that key the client falls back to defaults, and drift between the two causes a silent quota mismatch.
    @Test
    func aiContextRecipeMatchesCompileTimeDefaults() {
        #expect(rules.aiContextRecipe == AIContextRecipe.defaults)
    }

    /// Data integrity of the bundled rule table: no empty patterns, sets mutually exclusive, recognized app identifiers unique and at least one.
    @Test
    func bundledRuleTableIsCoherent() {
        for pattern in rules.aiPatterns + rules.emailPatterns + rules.workImPatterns + rules.personalChatPatterns + rules.browserUrlReaders {
            #expect(!pattern.trimmingCharacters(in: .whitespaces).isEmpty, "empty pattern: \(pattern)")
        }

        // Under contains semantics, cross-set duplicates make the priority order hit ambiguously, so they must stay mutually exclusive.
        let sets: [(String, [String])] = [
            ("ai", rules.aiPatterns),
            ("email", rules.emailPatterns),
            ("workIm", rules.workImPatterns),
            ("personalChat", rules.personalChatPatterns),
        ]
        for i in 0..<sets.count {
            for j in (i + 1)..<sets.count {
                let loweredA = Set(sets[i].1.map { $0.lowercased() })
                let loweredB = Set(sets[j].1.map { $0.lowercased() })
                #expect(loweredA.isDisjoint(with: loweredB), "duplicate between \(sets[i].0) and \(sets[j].0)")
                // Substring containment is equally dangerous: one input URL hitting two sets at once makes the result depend on array order
                for a in loweredA {
                    for b in loweredB where b.contains(a) {
                        Issue.record("substring conflict: '\(a)' ⊂ '\(b)'")
                    }
                }
            }
        }

        var seen: [String: String] = [:]
        for app in rules.recognizedApps {
            guard let url = app.url, !url.isEmpty else { continue }
            if let prev = seen[url] {
                Issue.record("duplicate url '\(url)' on \(prev) and \(app.appName)")
            }
            seen[url] = app.appName
            #expect(!app.appName.isEmpty)
            // Pure-URL products (Google Docs / GitHub etc., 29 entries) are legitimate: bundleIds and url need at least one of them
            #expect(!app.bundleIds.isEmpty || (app.url?.isEmpty == false), "no identifier: \(app.appName)")
        }
    }
}
