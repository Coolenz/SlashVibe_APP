import Foundation
import Testing
@testable import SlashVibeApp

/// The app's preference store is the standard domain, unless a Debug launch names a domain of its own.
@Suite
@MainActor
struct AppPreferenceStoreTests {
    @Test
    func theStoreIsTheStandardDomainUnlessADebugLaunchNamesAnother() {
        #expect(AppPreferenceStore.resolve(environment: [:]) === UserDefaults.standard)
        #expect(AppPreferenceStore.resolve(environment: [AppPreferenceStore.environmentKey: ""]) === UserDefaults.standard)

        // The domain is opened under the name the launch gave; nothing is kept on disk for this test.
        let named = VolatileDefaults(suiteName: nil)!
        var opened: [String] = []
        let resolved = AppPreferenceStore.resolve(environment: [AppPreferenceStore.environmentKey: "com.slashvibe.desktop.e2e"]) {
            opened.append($0)
            return named
        }
        #expect(resolved === named)
        #expect(opened == ["com.slashvibe.desktop.e2e"])
    }
}
