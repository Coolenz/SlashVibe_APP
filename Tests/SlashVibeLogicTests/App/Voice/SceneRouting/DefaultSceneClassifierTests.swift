import Foundation
import SlashVibeDomain
import Testing

/// Decision matrix (a subset of the scene-routing.md "Scene determination" matrix, run with the real rules).
/// The rules source is now `SceneRulesSource` and classify is async; the bundled rules serve as the test rules source.
@Suite
struct DefaultSceneClassifierTests {
    struct Row: Sendable {
        let bundleId: String
        let url: String?
        let expectedScene: Scene
        let expectedMatch: SceneMatchOrigin
    }

    private let rules = SceneRules(
        recognizedApps: [
            RecognizedApp(appName: "Slack", bundleIds: ["com.slack.Slack", "com.tinyspeck.slackmacgap"], url: "slack.com"),
            RecognizedApp(appName: "Gmail", bundleIds: ["com.google.Gmail"], url: "mail.google.com"),
            RecognizedApp(appName: "ChatGPT", bundleIds: ["com.openai.chat"], url: "chat.openai.com"),
        ],
        aiPatterns: ["com.openai.chat", "chatgpt.com"],
        emailPatterns: ["com.apple.mail", "mail.google.com"],
        workImPatterns: ["com.slack.Slack", "teams.microsoft.com"],
        personalChatPatterns: ["web.whatsapp.com", "com.apple.MobileSMS"],
        browserUrlReaders: ["com.google.Chrome"]
    )
    private var classifier: DefaultSceneClassifier {
        DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider(rules: rules))
    }

    /// Decision matrix: bundleId hit, browser URL hit, unknown app fallback.
    @Test(arguments: [
        Row(bundleId: "com.apple.mail", url: nil, expectedScene: .email, expectedMatch: .bundleId),
        Row(bundleId: "com.google.Chrome", url: "https://chatgpt.com/c/abc", expectedScene: .ai, expectedMatch: .url),
        Row(bundleId: "com.example.unknown", url: nil, expectedScene: .other, expectedMatch: .fallback),
    ])
    func classifiesByBundleIdURLOrFallback(_ row: Row) async {
        let result = await classifier.classify(identity: AppIdentity(bundleId: row.bundleId, url: row.url))
        #expect(result.scene == row.expectedScene)
        #expect(result.matchedBy == row.expectedMatch)
        if row.expectedMatch == .fallback {
            #expect(result.matchedPattern == nil)
        }
    }

    /// Work IM takes priority over private chat: when the same pattern is in both sets, workIm hits first.
    @Test
    func workImHasPriorityOverPersonalChat() async {
        let rules = SceneRules(
            recognizedApps: [],
            aiPatterns: [],
            emailPatterns: [],
            workImPatterns: ["slack.com"],
            personalChatPatterns: ["slack.com"],
            browserUrlReaders: []
        )
        let classifier = DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider(rules: rules))
        let result = await classifier.classify(
            identity: AppIdentity(bundleId: "com.google.Chrome", url: "https://slack.com/")
        )
        #expect(result.scene == .workIm)
    }

}
