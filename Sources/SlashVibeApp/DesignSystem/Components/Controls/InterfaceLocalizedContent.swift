import SwiftUI

/// Panel hosts use the same language environment as the main window. The
/// dependency is presentation-only and does not recreate stores or runtime.
struct InterfaceLocalizedContent<Content: View>: View {
    @AppStorage(AppLocale.preferenceKey, store: AppPreferenceStore.current) private var language = ""
    let content: Content
    var body: some View {
        let _ = language
        content.environment(\.locale, AppLocale.resolutionLocale)
    }
}
