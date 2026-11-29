import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite struct CodexAppServerQuotaClientTests {
    @Test(arguments: [
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
        "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex",
        "/Applications/ChatGPT.app/Contents/Resources/codex",
        "/Applications/Codex.app/Contents/Resources/codex",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
    ])
    func discoversInstalledCLI(path: String) {
        // Simulates only one layout being installed; the new desktop package has removed the old Resources/codex.
        let url = CodexAppServerQuotaClient.defaultExecutableURL { $0 == path }
        #expect(url?.path == path)
    }

    @Test func prefersCurrentDesktopBundleOverStandaloneCLI() {
        let desktop = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
        let installed = Set([desktop, "/opt/homebrew/bin/codex"])
        let url = CodexAppServerQuotaClient.defaultExecutableURL { installed.contains($0) }
        #expect(url?.path == desktop)
    }

    @Test func missingCLIIsUnavailable() {
        #expect(CodexAppServerQuotaClient.defaultExecutableURL { _ in false } == nil)
    }
}
