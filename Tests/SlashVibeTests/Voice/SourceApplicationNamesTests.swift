import SlashVibeDomain
import Testing
@testable import SlashVibeApp

@Suite
@MainActor
struct SourceApplicationNamesTests {
    @Test
    func hostLabelsAreShortWhileProductNamesStayIntact() {
        for (input, expected) in [("www.example.com", "example"), ("editor.example.co.uk", "example"), ("Gmail", "Gmail"), ("Google Docs", "Google Docs")] {
            #expect(SourceApplicationNames.shortWebsiteName(input) == expected)
        }
    }

    @Test
    func webpageNameSurvivesBrowserNameResolution() {
        for product in ["ChatGPT", "Gmail", "Google Docs"] {
            let source = DictationSourceContext(bundleIdentifier: "com.google.Chrome", appName: product, scene: .ai, matchedBy: .url)
            #expect(SourceApplicationNames.displayName(for: source, installedName: { _ in
                Issue.record("A recognized webpage must retain its recorded product identity")
                return "Google Chrome"
            }) == "\(product) · Google Chrome")
        }
    }

    @Test
    func recordedNameIsKeptAfterApplicationIsRemoved() {
        let source = DictationSourceContext(bundleIdentifier: "com.example.editor", appName: "My Editor", scene: .other, matchedBy: .fallback)
        #expect(SourceApplicationNames.displayName(for: source, installedName: { _ in nil }) == "My Editor")
    }

}
