import Foundation
import SlashVibeDomain

/// Loader for the bundled scene-rules JSON. Decodes `SceneRules` from the `scene-rules.json` bundle resource.
///
/// A missing bundle resource = a broken build, fail-fast (`preconditionFailure`), with no silent degradation.
/// This matches the project's "let it crash" principle: bundle resources are build products, and a missing one should not be papered over at runtime.
/// When the JSON does not deliver the `aiContextRecipe` key (AX screen context quota for AI scenes),
/// it falls back to the compile-time default. The leftover remote key nearbyContentRecipes remains ignored.
public enum BundleSceneRulesLoader {
    /// Loads `scene-rules.json` from `Bundle.main`. Missing resource or parse failure → `preconditionFailure`.
    public static func load(bundle: Bundle = .main) -> SceneRules {
        guard let url = bundle.url(forResource: "scene-rules", withExtension: "json") else {
            preconditionFailure("scene-rules.json bundle resource missing — build is broken")
        }
        do {
            let data = try Data(contentsOf: url)
            let body = try JSONDecoder().decode(BundleSceneRulesBody.self, from: data)
            return body.toDomain()
        } catch {
            preconditionFailure("scene-rules.json decode failed: \(error) — build is broken")
        }
    }
}

private struct BundleSceneRulesBody: Decodable {
    let recognizedApps: [RecognizedAppBody]
    let aiPatterns: [String]
    let emailPatterns: [String]
    let workImPatterns: [String]
    let personalChatPatterns: [String]
    let browserUrlReaders: [String]
    let aiContextRecipe: AIContextRecipeBody?

    func toDomain() -> SceneRules {
        SceneRules(
            recognizedApps: recognizedApps.map(\.toDomain),
            aiPatterns: aiPatterns,
            emailPatterns: emailPatterns,
            workImPatterns: workImPatterns,
            personalChatPatterns: personalChatPatterns,
            browserUrlReaders: browserUrlReaders,
            aiContextRecipe: aiContextRecipe?.toDomain ?? .defaults
        )
    }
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
