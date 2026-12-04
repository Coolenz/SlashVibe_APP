import SwiftUI

/// Packaged Night typefaces. Night type sizes follow the 1280 / 1440 desktop density.
/// Packaged Night typefaces.
///
/// The main window (pages, settings, dialogs) uses only the semantic sizes below; values are for the design spec's 1440 width, scaled via `Theme.Layout.night`.
/// Exceptions: the onboarding pages use the reading scale of `onboarding(size:)`; the recording capsule and the learned-word toast use `Compact`; Agent Island and the simulated device window use the main-window roles.
enum Typography {
    /// Semantic sizes. rawValue is the design spec font size.
    enum Role: CGFloat {
        /// Large number on the home page.
        case display = 48
        /// Page title: home, transcription records, personal vocabulary, plugin page.
        case pageTitle = 32
        /// Settings section title, dialog title.
        case chapterTitle = 24
        /// Title of a page empty state (transcription records, personal vocabulary empty).
        case emptyTitle = 18
        /// Card title, group title.
        case sectionTitle = 16
        /// Body text, settings row title.
        case body = 14
        /// Buttons, dropdowns, inputs, cells.
        case control = 13
        /// Descriptions, hints, meta info, table headers, badges, key labels, small labels. The smallest size in the main window outside body text (final v133).
        case caption = 12
        /// Used only for the small icon size of `symbol(_:)`, not for text.
        case micro = 11
        /// Numbers in count badges (sidebar notification count), the only size below 12.
        case badgeDigit = 10

        /// Titles use Space Grotesk, the rest use Geist.
        var isHeading: Bool { rawValue >= Role.sectionTitle.rawValue }
    }

    static func text(_ role: Role, _ weight: Font.Weight = .regular) -> Font {
        role.isHeading ? spaceGrotesk(size: role.rawValue, weight: weight) : geist(size: role.rawValue, weight: weight)
    }

    static func display(_ weight: Font.Weight = .medium) -> Font { text(.display, weight) }
    static func pageTitle(_ weight: Font.Weight = .medium) -> Font { text(.pageTitle, weight) }
    static func chapterTitle(_ weight: Font.Weight = .medium) -> Font { text(.chapterTitle, weight) }
    static func sectionTitle(_ weight: Font.Weight = .medium) -> Font { text(.sectionTitle, weight) }
    static func emptyTitle(_ weight: Font.Weight = .medium) -> Font { text(.emptyTitle, weight) }
    static func body(_ weight: Font.Weight = .regular) -> Font { text(.body, weight) }
    static func control(_ weight: Font.Weight = .regular) -> Font { text(.control, weight) }
    static func caption(_ weight: Font.Weight = .regular) -> Font { text(.caption, weight) }
    /// Small labels and badges: the same size as `caption` (smallest 12 in the main window).
    static func micro(_ weight: Font.Weight = .regular) -> Font { text(.caption, weight) }
    static func badgeDigit(_ weight: Font.Weight = .bold) -> Font { text(.badgeDigit, weight) }

    /// Monospace: file paths, shortcut notation.
    static func mono(_ weight: Font.Weight = .regular) -> Font {
        .system(size: Theme.Layout.night(Role.caption.rawValue), weight: weight, design: .monospaced)
    }

    /// SF Symbols icons, the same size tier as the text they sit with.
    static func symbol(_ role: Role, _ weight: Font.Weight = .regular) -> Font {
        .system(size: Theme.Layout.night(role.rawValue), weight: weight)
    }

    /// Compact system font size used by floating layers (recording capsule, Agent Island, simulated device); does not scale with the main window.
    enum Compact {
        static func title() -> Font { spaceGrotesk(size: 15, weight: .regular) }
        static func body() -> Font { .system(size: 13, weight: .regular) }
        static func caption() -> Font { .system(size: 12, weight: .regular) }
        static func micro() -> Font { .system(size: 11, weight: .medium) }
        static func icon() -> Font { .system(size: 14, weight: .medium) }
    }

    /// Onboarding uses a quieter reading scale at the 1280pt desktop size:
    /// a 48pt design heading becomes 32pt, 24pt body becomes 16pt.
    /// Supporting labels never drop below 12pt.
    static func onboarding(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        spaceGrotesk(size: max(12 / Theme.Layout.nightScale, size * 0.75), weight: weight)
    }

    static func spaceGrotesk(size: CGFloat, weight: Font.Weight) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black:
            name = "SpaceGrotesk-Bold"
        case .medium, .semibold:
            name = "SpaceGrotesk-Medium"
        case .light, .ultraLight, .thin:
            name = "SpaceGrotesk-Light"
        default:
            name = "SpaceGrotesk-Regular"
        }
        return .custom(AppLocale.resolvedIdentifier == "zh-Hans" ? cjkName(weight) : name, fixedSize: Theme.Layout.night(size))
    }

    static func geist(size: CGFloat, weight: Font.Weight) -> Font {
        let name = weight == .light ? "Geist-Light" : (weight == .medium || weight == .semibold ? "Geist-Medium" : "Geist-Regular")
        return .custom(AppLocale.resolvedIdentifier == "zh-Hans" ? cjkName(weight) : name, fixedSize: Theme.Layout.night(size))
    }

    /// Chinese uses the bundled Source Han Sans variable font, taking named instances by weight (`NotoSansSC-VF.ttf` has nine built-in weights, Thin…Black).
    private static func cjkName(_ weight: Font.Weight) -> String {
        switch weight {
        case .ultraLight, .thin: "NotoSansSC-Thin_ExtraLight"
        case .light: "NotoSansSC-Thin_Light"
        case .medium: "NotoSansSC-Thin_Medium"
        case .semibold: "NotoSansSC-Thin_SemiBold"
        case .bold: "NotoSansSC-Thin_Bold"
        case .heavy, .black: "NotoSansSC-Thin_Black"
        default: "NotoSansSC-Thin_Regular"
        }
    }
}
