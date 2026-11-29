import Foundation
import Testing
@testable import SlashVibeApp

@Suite
struct PluginPageThemeTests {
    /// The style variable table of `sdk/docs/page.md` is a contract handed to authors: matching the injected real values cell by cell keeps the docs from drifting.
    @Test func documentedVariablesMatchTheInjectedOnes() throws {
        let page = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("sdk/docs/page.md")
        let lines = try String(contentsOf: page, encoding: .utf8).components(separatedBy: "\n")
        var documented: [String: [Bool: String]] = [:]
        for line in lines {
            guard let match = line.wholeMatch(of: #/^\| `(--[a-z0-9]+)` \| `([^`]+)` \| `([^`]+)` \|.*$/#) else { continue }
            let name = String(match.output.1)
            documented[name, default: [:]][true] = String(match.output.2)
            documented[name, default: [:]][false] = String(match.output.3)
        }
        #expect(!documented.isEmpty)
        for isDark in [true, false] {
            let theme = isDark ? "dark" : "light"
            let injected = PluginPageTheme(isDark: isDark, languageCode: "en").cssVariables
            #expect(Set(documented.keys) == Set(injected.keys), "\(theme): variable name set of docs vs. injected")
            for (name, value) in injected {
                let shown = documented[name]?[isDark] ?? "missing"
                #expect(shown == value, "\(name) (\(theme)): docs \(shown), injected \(value)")
            }
        }
        let script = PluginPageTheme(isDark: true, languageCode: "en").injectionScript(fontFaces: "")
        #expect(script.contains("--sv-inset-x:48px"))
        #expect(script.contains("--sv-inset-bottom:32px"))
    }

    /// Official plugins are not bundled with the App: like third-party plugins they are installed separately into `~/.slashvibe/plugins/`.
    @Test func officialPluginsDoNotShipInsideTheApp() {
        let pages = Bundle.main.resourceURL!.appendingPathComponent("EmbeddedPages")
        #expect(!FileManager.default.fileExists(atPath: pages.path))
    }
}
