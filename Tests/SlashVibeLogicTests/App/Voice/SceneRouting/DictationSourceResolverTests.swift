import Testing
import SlashVibeDomain
@testable import SlashVibeApplication

@Suite
struct DictationSourceResolverTests {
    struct Row: Sendable {
        let bundleId: String
        let url: String?
        let classification: SceneClassification
        let applicationName: String?
        let expectedAppName: String
        let expectedBundleId: String
        let expectedScene: Scene
    }

    /// Resolution matrix: an unknown site keeps only the host, recognized products are kept, no site is invented without a URL,
    /// native apps stay native, browser-internal pages are not filed.
    @Test(arguments: [
        Row(
            bundleId: "com.google.Chrome",
            url: "https://user:password@private.example.com/message/secret?token=secret#body",
            classification: SceneClassification(scene: .other, matchedBy: .fallback, appName: "Google Chrome"),
            applicationName: "Google Chrome",
            expectedAppName: "private.example.com",
            expectedBundleId: "com.google.Chrome",
            expectedScene: .other
        ),
        Row(
            bundleId: "com.google.Chrome",
            url: "https://mail.google.com/mail/u/0",
            classification: SceneClassification(scene: .email, matchedBy: .url, appName: "Gmail"),
            applicationName: "Google Chrome",
            expectedAppName: "Gmail",
            expectedBundleId: "com.google.Chrome",
            expectedScene: .email
        ),
        Row(
            bundleId: "com.google.Chrome",
            url: nil,
            classification: SceneClassification(scene: .other, matchedBy: .fallback),
            applicationName: "Google Chrome",
            expectedAppName: "Google Chrome",
            expectedBundleId: "com.google.Chrome",
            expectedScene: .other
        ),
        Row(
            bundleId: "com.openai.codex",
            url: nil,
            classification: SceneClassification(scene: .ai, matchedBy: .bundleId),
            applicationName: "Codex",
            expectedAppName: "Codex",
            expectedBundleId: "com.openai.codex",
            expectedScene: .ai
        ),
        Row(
            bundleId: "com.google.Chrome",
            url: "chrome://settings/passwords",
            classification: SceneClassification(scene: .other, matchedBy: .fallback),
            applicationName: "Google Chrome",
            expectedAppName: "Google Chrome",
            expectedBundleId: "com.google.Chrome",
            expectedScene: .other
        ),
    ])
    func resolvesSource(_ row: Row) {
        let result = DictationSourceResolver.resolve(
            identity: AppIdentity(bundleId: row.bundleId, url: row.url, displayName: row.applicationName),
            classification: row.classification,
            applicationName: row.applicationName
        )
        #expect(result?.appName == row.expectedAppName)
        #expect(result?.bundleIdentifier == row.expectedBundleId)
        #expect(result?.scene == row.expectedScene)
    }
}
