import Carbon.HIToolbox
import Foundation

/// Global voice trigger shortcut: fixed ⌃⌥⌘R, an in-app constant.
/// Not persisted and not configurable: there is no entry UI, and a persisted value that goes stale cannot self-heal, so machines would end up displaying different shortcuts.
public enum RecordingShortcut {
    public static let keyCode: UInt32 = UInt32(kVK_ANSI_R)
    public static let modifiers: UInt32 = UInt32(controlKey | optionKey | cmdKey)

    public static let displayString = "Control + Option + Command + R"
}
