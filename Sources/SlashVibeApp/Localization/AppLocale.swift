import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Single source of truth for the UI language: the persisted user choice (`AppPreferenceKeys.Locale.selection`)
/// takes priority; when none is chosen, it falls back to the `CFBundleLocalizations` declaration in `Config/Info.plist`
/// ∩ the system preferred languages. During development the declaration contains only `en` (what you see developing on a Chinese system = what English users see);
/// once the Chinese adaptation is complete, adding `zh-Hans` to the declaration switches everything over, and the catalog's Chinese copy is
/// continuously checked for completeness against the declared languages by `Scripts/checks/check_localization.sh`.
///
/// Does not rely on process-level CFBundle automatic language resolution: measured to ignore the declaration when the system language is zh,
/// so it must be resolved explicitly (see `L10n.resolvedBundle`). String Catalogs and Foundation
/// formatting both go through the same locale resolution on every read.
enum AppLocale {
    static let preferenceKey = AppPreferenceKeys.Locale.selection

    static var resolvedIdentifier: String {
        if let selection = AppPreferenceStore.current.string(forKey: preferenceKey),
           ["en", "zh-Hans"].contains(selection) {
            return selection
        }
        if AppPreferenceStore.current.string(forKey: preferenceKey) == "zh" { return "zh-Hans" }
        return systemIdentifier
    }

    private static let systemIdentifier: String = {
        let declared = (Bundle.main.object(forInfoDictionaryKey: "CFBundleLocalizations") as? [String]) ?? []
        let available = declared.isEmpty ? ["en"] : declared
        let declaredLanguages = available.map {
            (raw: $0, language: Locale(identifier: $0).language.languageCode?.identifier)
        }
        for preferred in Locale.preferredLanguages {
            if available.contains(preferred) { return preferred }
            let language = Locale(identifier: preferred).language.languageCode?.identifier
            if let match = declaredLanguages.first(where: { $0.language == language })?.raw {
                return match
            }
        }
        return available.first ?? "en"
    }()

    /// Lookup locale for `String(localized: LocalizedStringResource)`.
    /// LSR.locale is the only parameter that actually controls the lookup language at runtime (measured:
    /// the same-named parameter of `String(localized:locale:)` does not affect lookup).
    static var resolutionLocale: Locale { Locale(identifier: resolvedIdentifier) }
}
