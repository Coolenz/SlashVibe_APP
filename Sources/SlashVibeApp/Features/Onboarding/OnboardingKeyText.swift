import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

/// Every mention of a controller key ("KEY2", "Press KEY2" in Chinese) carries that key's
/// glyph inline, so copy never relies on the 3 · 2 · 1 left-to-right order.
enum OnboardingKeyText {
    enum Segment: Equatable { case text(String), key(String) }

    private static let icons = ["1": "OnboardingHardwareDictate", "2": "OnboardingHardwareSend", "3": "OnboardingHardwareCancel"]
    // Longer Chinese verbs first so the glyph precedes the whole phrase.
    private static let pattern = try! NSRegularExpression(pattern: "(?:\u{6309}\u{4E0B} ?|\u{6309} ?)?KEY ?([123])") // optional Chinese prefixes "press" / "press down" before KEY

    /// `.key(number)` marks where a glyph goes, immediately before its phrase.
    static func segments(_ string: String) -> [Segment] {
        let source = string as NSString
        var result: [Segment] = []
        var cursor = 0
        for match in pattern.matches(in: string, range: NSRange(location: 0, length: source.length)) {
            if match.range.location > cursor {
                result.append(.text(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))))
            }
            result.append(.key(source.substring(with: match.range(at: 1))))
            result.append(.text(" " + source.substring(with: match.range)))
            cursor = match.range.location + match.range.length
        }
        if cursor < source.length { result.append(.text(source.substring(from: cursor))) }
        return result
    }

    static func text(_ string: String, iconSize: CGFloat) -> Text {
        segments(string).reduce(Text("")) { text, segment in
            switch segment {
            case .text(let value): return text + Text(value)
            case .key(let number):
                return text + Text(Image(nsImage: glyph(icons[number]!, size: iconSize))).baselineOffset(-iconSize * 0.18)
            }
        }
    }

    private static func glyph(_ name: String, size: CGFloat) -> NSImage {
        guard let asset = NSImage(named: name)?.copy() as? NSImage else {
            preconditionFailure("Missing onboarding key glyph \(name)")
        }
        asset.size = NSSize(width: size, height: size)
        asset.isTemplate = true
        return asset
    }
}
