import Foundation

/// Shortcut notation in the file: `cmd+enter`, `cmd+shift+k`. Modifiers come first; the last segment is the key name.
/// Key codes follow the macOS ANSI-layout virtual key codes (Carbon `kVK_*`); letter keys are sent by physical position on non-QWERTY layouts.
public struct KeymapShortcut: Hashable, Sendable {
    public enum Modifier: String, CaseIterable, Sendable, Hashable {
        case control, option, shift, command

        var symbol: String {
            switch self {
            case .control: "⌃"
            case .option: "⌥"
            case .shift: "⇧"
            case .command: "⌘"
            }
        }
    }

    public let modifiers: Set<Modifier>
    public let key: String
    public let keyCode: UInt16

    public init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !last.isEmpty else { return nil }
        var modifiers = Set<Modifier>()
        for part in parts.dropLast() {
            guard let modifier = Self.modifierNames[part] else { return nil }
            modifiers.insert(modifier)
        }
        let name = Self.keyAliases[last] ?? last
        guard let code = Self.keyCodes[name] else { return nil }
        self.modifiers = modifiers
        self.key = name
        self.keyCode = code
    }

    /// Generated from a key pressed on the keyboard (used for recording in the settings page); returns nil for keys not in `keyCodes`.
    public init?(keyCode: UInt16, modifiers: Set<Modifier>) {
        guard let name = Self.keyNames[keyCode] else { return nil }
        self.modifiers = modifiers
        self.key = name
        self.keyCode = keyCode
    }

    /// The canonical form written back to the file.
    public var text: String {
        (Modifier.allCases.filter(modifiers.contains).map { $0.fileName } + [key]).joined(separator: "+")
    }

    /// The form displayed in the UI, e.g. `⌘↩`.
    public var display: String {
        Modifier.allCases.filter(modifiers.contains).map(\.symbol).joined() + (Self.keySymbols[key] ?? key.uppercased())
    }

    private static let modifierNames: [String: Modifier] = [
        "cmd": .command, "command": .command, "⌘": .command,
        "shift": .shift, "⇧": .shift,
        "alt": .option, "opt": .option, "option": .option, "⌥": .option,
        "ctrl": .control, "control": .control, "⌃": .control,
    ]

    private static let keyAliases: [String: String] = [
        "return": "enter", "↩": "enter", "esc": "escape", "backspace": "delete", "⌫": "delete",
        "↑": "up", "↓": "down", "←": "left", "→": "right",
    ]

    private static let keySymbols: [String: String] = [
        "enter": "↩", "tab": "⇥", "space": "Space", "escape": "⎋", "delete": "⌫",
        "up": "↑", "down": "↓", "left": "←", "right": "→",
    ]

    private static let keyNames: [UInt16: String] = Dictionary(keyCodes.map { ($0.value, $0.key) }) { first, _ in first }

    static let keyCodes: [String: UInt16] = {
        var codes: [String: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
            "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
            "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
            "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
            "enter": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53,
            "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (index, code) in functionKeys.enumerated() { codes["f\(index + 1)"] = code }
        return codes
    }()
}

private extension KeymapShortcut.Modifier {
    var fileName: String {
        switch self {
        case .control: "ctrl"
        case .option: "alt"
        case .shift: "shift"
        case .command: "cmd"
        }
    }
}
