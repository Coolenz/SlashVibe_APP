import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeApp

@Suite("RecordingOverlayView", .serialized)
struct RecordingOverlayViewTests {
    @Test @MainActor
    func genericFailureCopyDoesNotClaimLocalNetworkIsUnavailable() {
        let savedLanguage = UserDefaults.standard.object(forKey: AppLocale.preferenceKey)
        defer { UserDefaults.standard.set(savedLanguage, forKey: AppLocale.preferenceKey) }
        for (language, generic, offline) in [
            ("en", "Voice input failed\nPlease try again later", "Network unavailable\nCheck your connection"),
            ("zh-Hans", "\u{8BED}\u{97F3}\u{8F93}\u{5165}\u{5931}\u{8D25}\n\u{8BF7}\u{7A0D}\u{540E}\u{91CD}\u{8BD5}", "\u{7F51}\u{7EDC}\u{4E0D}\u{53EF}\u{7528}\n\u{8BF7}\u{68C0}\u{67E5}\u{7F51}\u{7EDC}\u{8FDE}\u{63A5}") // Chinese (Simplified) expected overlay messages: "Voice input failed / Please try again later", "Network unavailable / Check your network connection"
        ] {
            UserDefaults.standard.set(language, forKey: AppLocale.preferenceKey)
            #expect(L10n.resolve(UserFacingMessage(key: "voice.error.internal")) == generic)
            #expect(L10n.resolve(UserFacingMessage(key: "voice.error.networkUnavailable")) == offline)
        }
    }
}
