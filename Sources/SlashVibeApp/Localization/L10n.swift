import Foundation
import SlashVibeDomain

/// Localization core. All copy is fetched through a single strict path:
/// - The resolved language is decided by `AppLocale.resolvedIdentifier` (Info.plist declaration ∩ system languages),
///   and the matching `.lproj` is located manually; process-level CFBundle automatic resolution ignores the declaration and cannot be relied on.
/// - A missing key is a preconditionFailure; coverage is guarded in both directions
///   (call-site keys ↔ catalog tables) by `Scripts/checks/check_localization.sh`, so this assertion is unreachable.
/// - Accessors (`L10n+*.swift`) provide compile-time symbols; call sites never use bare string keys.
enum L10n {
    private static let missingSentinel = "\u{F8FF}slashvibe.missing-key"
    private static let appDeviceTable = "AppDevice"

    private static var resolvedBundle: Bundle {
        let url = Bundle.main.url(forResource: AppLocale.resolvedIdentifier, withExtension: "lproj")
        return url.flatMap(Bundle.init(url:)) ?? Bundle.main
    }

    private static var resolvedLocale: Locale { AppLocale.resolutionLocale }

    static func string(_ key: String, table: String, arguments: [CVarArg] = []) -> String {
        let format = resolvedBundle.localizedString(forKey: key, value: missingSentinel, table: table)
        if format == missingSentinel {
            preconditionFailure(
                "Missing localization table=\(table) key=\(key) bundle=\(Bundle.main.bundleURL.path)"
            )
        }
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: resolvedLocale, arguments: arguments)
    }

    /// Transitional accessor for embedded Screen settings; the literal key is still
    /// checked in both directions by `check_localization.py` at view-local `device(...)` call sites.
    static func appDevice(_ key: String) -> String {
        string(key, table: appDeviceTable)
    }

    /// Resolves user-visible Domain-layer messages (routed to the `Voice` table).
    static func resolve(_ message: UserFacingMessage) -> String {
        string(message.key, table: "Voice", arguments: message.arguments)
    }
}
