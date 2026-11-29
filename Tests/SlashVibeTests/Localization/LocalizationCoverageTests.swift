import Foundation
import Testing
import SlashVibeApplication
import SlashVibeDomain
@testable import SlashVibeApp

/// Localization runtime coverage tests. Static coverage is guarded by `Scripts/checks/check_localization.sh`
/// (call-site key <-> catalog two-way check); this adds runtime assertions:
/// when a key is missing, `String(localized:)` echoes the original key, and the echo counts as a failure.
@Suite("LocalizationCoverage", .serialized)
@MainActor
struct LocalizationCoverageTests {
    /// Override only the test process's volatile launch-argument domain. Never
    /// persist a language selection into the user's real App preferences.
    private func withLanguage(_ identifier: String, body: () -> Void) {
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var override = previous
        override[AppLocale.preferenceKey] = identifier
        defaults.setVolatileDomain(override, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }
        body()
    }

    private func assertResolved(_ value: String, key: String) {
        #expect(!value.isEmpty, "empty localization for \(key)")
        #expect(value != key, "key echo (missing entry) for \(key)")
    }

    @Test
    func userFacingMessageBridgeResolvesWithoutEcho() {
        assertResolved(
            L10n.resolve(UserFacingMessage(key: "voice.error.internal")),
            key: "voice.error.internal"
        )
        assertResolved(L10n.resolve(L10n.Voice.ready), key: "ready")
    }

}
