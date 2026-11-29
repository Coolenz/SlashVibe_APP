import AppKit
import SwiftUI

/// Shared tokens. Creator Night main-window geometry uses 1440 × 900;
/// existing compact overlay typography remains scoped to its surfaces.
enum Theme {
    /// Two day/night color sets. Value source: the main window design spec Page v2 "Size and color" table and the canvas CSS variables
    /// (`--side / --main / --card …`; night is `.sv`, day is `.sv[data-theme="light"]`).
    /// Each token is a dynamic color resolved with NSAppearance; the appearance is switched uniformly by `AppAppearance`.
    enum Colors {
        static let shellBackground = Color.adaptive(dark: 0x1C1C1C, light: 0xEFEFEC)
        static let mainBackground = Color.adaptive(dark: 0x111111, light: 0xF8F8F6)
        static let inkPrimary = Color.adaptive(dark: 0xFCFCFB, light: 0x151515)
        static let inkMuted = Color.adaptive(dark: 0x8E8E8E, light: 0x6B6B6B)
        /// Design spec `--acc`: neon-green text at night, black text by day (links also get a neon underline).
        static let accentGreen = Color.adaptive(dark: 0x72FF47, light: 0x111111)
        /// Design spec `--brand`: slash mark, progress bar, quota ring.
        static let logoAccent = Color.adaptive(dark: 0x72FF47, light: 0x3CC700)
        /// Design spec `--accfill`: solid primary button, page number, switch knob; the same color day and night, with text on top using `onAccent`.
        static let accentFill = Color(hex: 0x72FF47)
        static let onAccent = Color(hex: 0x111111)
        /// Accent button (design spec `.st-btn.acc`): outline with green text at night, neon-green solid with black text by day.
        static let accentOutlineText = Color.adaptive(dark: 0x72FF47, light: 0x111111)
        static let accentOutlineFill = Color.adaptive(dark: 0x242424, light: 0x72FF47)
        static let accentOutlineBorder = Color(hex: 0x72FF47)
        /// Button states (design spec "Interaction states" board).
        static let primaryHover = Color(hex: 0x8CFF68)
        static let primaryPressed = Color(hex: 0x5FE03A)
        static let secondaryHover = Color.adaptive(dark: 0x2E2E2E, light: 0xE2E2DE)
        static let secondaryPressed = Color.adaptive(dark: 0x383838, light: 0xD8D8D3)
        static let accentButtonHover = Color.adaptive(dark: 0x72FF47, darkAlpha: 0.10, light: 0x8CFF68)
        static let accentButtonPressed = Color.adaptive(dark: 0x72FF47, darkAlpha: 0.18, light: 0x5FE03A)
        /// Accent button background: at night it keeps the background of its size tier (page-header card color, otherwise control color) + green outline; by day a neon-green solid.
        static func accentButtonFill(onCard: Bool) -> Color { onCard ? pageAccentFill : accentOutlineFill }
        /// Page-level accent button (`.pg-btn.acc`): card background with green outline at night, neon-green solid by day.
        static let pageAccentFill = Color.adaptive(dark: 0x1A1A1A, light: 0x72FF47)
        static let surfaceTint = Color.adaptive(dark: 0xFCFCFB, darkAlpha: 0.05, light: 0x000000, lightAlpha: 0.04)
        static let surfaceStrong = Color.adaptive(dark: 0x2B2B2B, light: 0xE3E3DF)
        static let controlTint = Color.adaptive(dark: 0xFCFCFB, darkAlpha: 0.08, light: 0x000000, lightAlpha: 0.06)
        static let controlTintHover = Color.adaptive(dark: 0xFCFCFB, darkAlpha: 0.12, light: 0x000000, lightAlpha: 0.09)
        static let controlTintPressed = Color.adaptive(dark: 0xFCFCFB, darkAlpha: 0.06, light: 0x000000, lightAlpha: 0.04)
        static let toggleOnTrack = Color(hex: 0x72FF47).opacity(0.28)
        static let toggleOnTrackHover = Color(hex: 0x72FF47).opacity(0.36)
        static let navSelectedText = accentGreen
        static let navSelectedBar = accentGreen
        /// Design spec `--sel`: white 8% at night, neon-green solid by day.
        static let navSelectedPillFill = Color.adaptive(dark: 0xFFFFFF, darkAlpha: 0.08, light: 0x72FF47)
        static let hoverFill = Color.adaptive(dark: 0xFFFFFF, darkAlpha: 0.08, light: 0x000000, lightAlpha: 0.06)
        static let divider = Color.adaptive(dark: 0x2A2A2A, light: 0xE3E3DF)

        // Shared form / overlay aliases
        static let bg = shellBackground
        static let window = mainBackground
        static let sidebar = shellBackground
        static let ink = inkPrimary
        static let ink2 = Color.adaptive(dark: 0xC8C8C8, light: 0x2B2B2B)
        static let ink3 = inkMuted
        static let ink4 = Color.adaptive(dark: 0x5A5A5A, light: 0xA6A6A2)
        /// Design spec `--tx2`: unselected sidebar items, icons.
        static let inkSecondaryStrong = Color.adaptive(dark: 0xE8EEF1, light: 0x2B2B2B)
        /// Design spec `--ic2`.
        static let iconMuted = Color.adaptive(dark: 0xAAAAAA, light: 0x8A8A8A)

        // Forms / overlays text roles — Figma dark + ink2 mid-tier
        static let textPrimary = inkPrimary
        static let textSecondary = ink2
        static let textMuted = inkMuted

        static let rule = divider
        static let ruleSoft = Color.adaptive(dark: 0xFCFCFB, darkAlpha: 0.06, light: 0x000000, lightAlpha: 0.08)
        static let accent = accentGreen
        static let accentDeep = logoAccent
        static let accentSoft = Color(hex: 0x72FF47).opacity(0.16)
        static let deviceBg = mainBackground
        static let deviceInk = inkPrimary
        static let deviceInk2 = inkMuted
        /// Design spec `--card2`.
        static let cardFill = Color.adaptive(dark: 0x1A1A1A, light: 0xFFFFFF)
        /// Design spec `--card`.
        static let dashboardCardFill = Color.adaptive(dark: 0x151515, light: 0xFFFFFF)
        /// Design spec `--cardbd`: no outline at night; white cards by day need a thin outline.
        static let cardBorder = Color.adaptive(dark: 0x000000, darkAlpha: 0, light: 0xE6E6E2)
        static let notImplemented = Color(hex: 0xFF3B30)
        /// Design spec `--ctl`.
        static let nightControl = Color.adaptive(dark: 0x242424, light: 0xECECE8)
        /// Design spec `--bd`.
        static let nightBorder = Color.adaptive(dark: 0x2E2E2E, light: 0xDADAD5)
        static let error = Color.adaptive(dark: 0xFF5473, light: 0xC8143A)
        static let warning = Color.adaptive(dark: 0xFEE62A, light: 0x8A6D00)
        static let recordingRed = Color(hex: 0xD12E2E)
        static let waitOrange = Color(hex: 0xFF9800)
        static let boardWaiting = Color(hex: 0xFEE62A)
        static let boardReady = Color(hex: 0x00FF00)
        static let boardReadyLamp = Color(hex: 0x4FFF2E)
        static let boardWorking = Color(hex: 0x4EAFFF)
        static let boardError = Color(hex: 0xFF5473)
        static let boardUnknown = Color.white.opacity(0.8)
        static let boardIdle = Color.white.opacity(0.8)
        static let boardNeutralLamp = Color(hex: 0x454545)

        // Floating layers and dialogs (design spec "Dialogs and floating layers" spec board `--pop / --popbd / --popline / --scrim`)
        static let popover = Color.adaptive(dark: 0x222222, light: 0xFFFFFF)
        static let popoverBorder = Color.adaptive(dark: 0xFFFFFF, darkAlpha: 0.08, light: 0xE3E3DF)
        static let popoverLine = Color.adaptive(dark: 0xFFFFFF, darkAlpha: 0.08, light: 0xECECE8)
        /// Agent Island panel background: same as the design spec device window (`V2DeviceWindow` `.dw`), pure black at night;
        /// by day it takes the main window content area background, with the card (`cardFill` white) lifting hierarchy on top.
        static let islandSurface = Color.adaptive(dark: 0x000000, light: 0xF8F8F6)
        static let scrim = Color.adaptive(dark: 0x000000, darkAlpha: 0.55, light: 0x111111, lightAlpha: 0.32)
        static let shadow = Color.adaptive(dark: 0x000000, darkAlpha: 0.55, light: 0x000000, lightAlpha: 0.14)
        /// Sidebar status card (`--stcard / --stbd`).
        static let statusCard = Color.adaptive(dark: 0x232323, light: 0xFFFFFF)
        static let statusCardBorder = Color.adaptive(dark: 0xFFFFFF, darkAlpha: 0.07, light: 0xE3E3DF)

        /// Plans dialog highlight column (design spec `--curbg`).
        static let currentPlanFill = Color.adaptive(dark: 0x72FF47, darkAlpha: 0.06, light: 0x72FF47, lightAlpha: 0.14)

        // Membership tiers and plugin colors (`--lite / --pro / --meet`)
        static let planLite = Color.adaptive(dark: 0xB59CFF, light: 0x6B4FD8)
        static let planPro = Color.adaptive(dark: 0xF5C451, light: 0x9A6B00)
        static let meeting = Color.adaptive(dark: 0x4EAFFF, light: 0x1E6FB8)
        static let creditsTodo = Color(hex: 0x9B7BFF)
        static let creditsMeeting = Color(hex: 0x4EAFFF)

        static let workspacePurple = Color(hex: 0x9B7BFF)
        static let workspaceOrange = Color(hex: 0xFF9A4A)
    }

    enum Layout {
        // Sidebar shell
        static let nightScale: CGFloat = 1280.0 / 1440.0
        static func night(_ value: CGFloat) -> CGFloat { value * nightScale }
        static let sidebarWidth: CGFloat = night(268)
        static let sidebarPaddingH: CGFloat = 27
        static let sidebarPaddingTop: CGFloat = 48
        static let sidebarPaddingBottom: CGFloat = 28
        static let sidebarHeaderSpacing: CGFloat = 40
        static let sidebarNavSpacing: CGFloat = 12

        static let sidebarNavItemWidth: CGFloat = 155
        static let sidebarNavItemHeight: CGFloat = 37
        static let sidebarNavSelectedBarWidth: CGFloat = 20
        static let sidebarNavPillOffsetX: CGFloat = 3
        static let sidebarNavPillWidth: CGFloat = 153
        static let sidebarNavTextLeading: CGFloat = 31
        static let sidebarWordmarkWidth: CGFloat = 103
        static let sidebarWordmarkHeight: CGFloat = 17

        static let sidebarFooterWidth: CGFloat = 128
        static let sidebarFooterHeight: CGFloat = 24
        static let sidebarFooterIconSpacing: CGFloat = 20
        static let sidebarFooterIconSize: CGFloat = 17
        static let sidebarFooterIconFontSize: CGFloat = 13

        // Main panel
        static let mainBackgroundRadius: CGFloat = 9
        static let mainContentPadding: CGFloat = night(48)
        static let mainPageTop: CGFloat = 36
        static let mainPageBottom: CGFloat = 28
        static let mainPageSpacing: CGFloat = 24
        static let mainPageHeaderHeight: CGFloat = night(71)

        // Page grid: shared by the main window pages (home, transcription records, personal vocabulary, plugin page, settings), applied by `PageContainer`.
        // Values: guides of design spec V2Main / V2Records (12 columns, gutter 20, 48 left and right) and settings page body width 760 (`.st-main>*`).
        // Main pages fill the width, with the title's left edge `pageMarginH` from the sidebar; settings body is limited to 760 width and centered in the main area.
        static let pageColumns = 12
        static let pageGutter: CGFloat = night(20)
        static let pageMarginH: CGFloat = mainContentPadding
        static let pageTop: CGFloat = mainPageTop
        static let pageBottom: CGFloat = mainPageBottom
        static let settingsContentMaxWidth: CGFloat = night(760)
        /// Height of the meta-info row above the page title ("39 records", "Last 7 days").
        static let pageMetaHeight: CGFloat = night(27)
        /// Pages without a meta-info row (plugin page, settings sections) leave this much room above the title, so the title sits at the same height as home, records, and vocabulary.
        static let pageTitleOffset: CGFloat = pageMetaHeight + night(4)

        /// Width of one column under body width `contentWidth` (left and right margins already removed).
        static func pageColumnWidth(contentWidth: CGFloat) -> CGFloat {
            max(0, (contentWidth - pageGutter * CGFloat(pageColumns - 1)) / CGFloat(pageColumns))
        }

        /// Width spanning `columns` columns (including the gutters between them).
        static func pageSpan(_ columns: Int, contentWidth: CGFloat) -> CGFloat {
            pageColumnWidth(contentWidth: contentWidth) * CGFloat(columns) + pageGutter * CGFloat(max(0, columns - 1))
        }

        static let contentCompactMaxWidth: CGFloat = 700
        static let contentRegularMaxWidth: CGFloat = 1_000

        // Settings / forms / overlays — not scaled with Shell/Home density
        static let settingsSidebarWidth: CGFloat = 168
        static let settingsWindowWidth: CGFloat = 840
        static let settingsWindowHeight: CGFloat = 560
        static let gridGap: CGFloat = 12
        static let popoverWidth: CGFloat = 390
        static let pillActionHeight: CGFloat = 32
        static let pillActionHeightCompact: CGFloat = 28
        static let pillActionPaddingX: CGFloat = 16
        static let pillActionPaddingXCompact: CGFloat = 12
        static let toggleWidth: CGFloat = 42
        static let toggleHeight: CGFloat = 24
        static let toggleThumbSize: CGFloat = 18
        static let toggleThumbInset: CGFloat = 3
        static let defaultWindowWidth: CGFloat = 1280
        static let minWindowHeight: CGFloat = 620
        static let defaultWindowHeight: CGFloat = 800
        static let minWindowWidth: CGFloat = 920
    }

    /// Corner radius uses only 6 / 8 / 12 / 16 (final v133, design spec values scaled by night). Switches and count badges use `Capsule()`.
    enum Radius {
        /// Settings-row buttons, inputs, dropdowns, small labels (`.st-btn / .st-in / .st-sel / .st-chip`).
        static let small: CGFloat = Layout.night(6)
        /// Cards, group panels, list blocks.
        static let card: CGFloat = Layout.night(12)
        /// Navigation items, icon buttons, dialog buttons, menu rows, cells.
        static let control: CGFloat = Layout.night(8)
        /// Dialogs, windows. Floating layers and dropdown menu panels use `card`.
        static let dialog: CGFloat = Layout.night(16)
        /// Small labels only in floating layers (recording capsule); not used in the main window.
        static let badge: CGFloat = 5
    }

    /// Spacing, 4/8 base (design spec values, scaled by night). For values not on a tier: control inner padding rounds down, spacing between blocks rounds up.
    enum Spacing {
        /// Used only for fine-tuning icon and text.
        static let xxs: CGFloat = Layout.night(2)
        /// Title and subtitle, icon and text.
        static let xs: CGFloat = Layout.night(4)
        /// Inside a control, in-row elements.
        static let sm: CGFloat = Layout.night(8)
        /// Row spacing within a card, button groups.
        static let md: CGFloat = Layout.night(12)
        /// Card vertical inner padding, between groups.
        static let lg: CGFloat = Layout.night(16)
        /// Grid column gap, between cards.
        static let xl: CGFloat = Layout.night(20)
        /// Card horizontal inner padding, large blocks within a page.
        static let xxl: CGFloat = Layout.night(24)
        /// Between page sections.
        static let xxxl: CGFloat = Layout.night(32)
        /// Page margin.
        static let page: CGFloat = Layout.night(48)
    }
}

extension Color {
    /// Dynamic color resolved by appearance: dark appearance takes `dark`, the rest take `light`.
    static func adaptive(dark: UInt32, darkAlpha: Double = 1, light: UInt32, lightAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    init(hex: UInt32) {
        let red = Double((hex >> 16) & 0xFF) / 255
        let green = Double((hex >> 8) & 0xFF) / 255
        let blue = Double(hex & 0xFF) / 255
        self.init(red: red, green: green, blue: blue)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: Double = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: CGFloat(alpha)
        )
    }
}

/// The design spec is drawn at 1440 width and the App's default window is 1280 wide: spacing and sizes are uniformly scaled by `Theme.Layout.nightScale` (font size is scaled by Typography).
@inline(__always) func nightScaled(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }
