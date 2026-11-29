import Foundation
import Testing
@testable import SlashVibeApplication

@Suite
struct KeymapFileCodecTests {
    private let cursor = "com.todesktop.230313mzl4w4u92"

    @Test
    func combinationsTakeAPressAndRoundTrip() {
        let json = #"{"version":1,"bindings":[{"key":"KEY2+KEY1","action":"window.next"},{"key":"KEY3+KEY1","press":"double","action":"undo"},{"key":"KEY3","press":"hold","action":"slashvibe.open"}]}"#
        let document = KeymapFileCodec.decode(Data(json.utf8))
        #expect(document.issues.isEmpty)
        #expect(document.keymap.action(for: .combo(held: .key2, pressed: .key1, press: .tap), app: nil) == .builtin(.windowNext))
        #expect(document.keymap.action(for: .combo(held: .key3, pressed: .key1, press: .double), app: nil) == .builtin(.undo))
        #expect(document.keymap.action(for: .single(.key3, .hold), app: nil) == .builtin(.openSlashVibe))
        let again = KeymapFileCodec.decode(KeymapFileCodec.encode(document))
        #expect(again.keymap == document.keymap)
    }

    @Test
    func scriptStepsRoundTripAndAreListedForReview() {
        let json = """
        {"version":1,"bindings":[
          {"key":"KEY2","press":"double","action":[{"shortcut":"cmd+c"},{"applescript":"tell application \\"Notes\\" to activate"}]},
          {"key":"KEY1","press":"double","action":{"shell":"open -a Calculator"}},
          {"key":"KEY3+KEY1","action":{"javascript":"Application('Finder').activate()"}}
        ]}
        """
        let document = KeymapFileCodec.decode(Data(json.utf8))
        #expect(document.problem == nil)
        #expect(document.issues.isEmpty)
        #expect(document.scripts.map(\.language) == [.applescript, .shell, .javascript])
        #expect(document.scripts[1].source == "open -a Calculator")
        let again = KeymapFileCodec.decode(KeymapFileCodec.encode(document))
        #expect(again.scripts == document.scripts)
    }

    @Test
    func emptyOrOversizedScriptIsSkippedWithReason() {
        let long = String(repeating: "a", count: KeymapScript.maxLength + 1)
        let json = """
        {"version":1,"bindings":[
          {"key":"KEY2","press":"double","action":{"shell":"  "}},
          {"key":"KEY1","press":"double","action":{"shell":"\(long)"}}
        ]}
        """
        let document = KeymapFileCodec.decode(Data(json.utf8))
        #expect(document.issues.map(\.reason) == [.emptyValue("shell"), .scriptTooLong])
        #expect(document.scripts.isEmpty)
    }

    @Test
    func decodesTheDocumentedExample() {
        let json = """
        {"version":1,"bindings":[
          {"key":"KEY2","press":"double","action":"window.next"},
          {"key":"KEY3+KEY2","action":"slashvibe.open"},
          {"key":"KEY2","press":"tap","when":{"app":"\(cursor)"},"action":{"shortcut":"cmd+enter"}}
        ]}
        """
        let document = KeymapFileCodec.decode(Data(json.utf8))
        #expect(document.problem == nil)
        #expect(document.issues.isEmpty)
        let map = document.keymap
        #expect(map.action(for: .single(.key2, .double), app: nil) == .builtin(.windowNext))
        #expect(map.action(for: .combo(held: .key3, pressed: .key2, press: .tap), app: nil) == .builtin(.openSlashVibe))
        #expect(map.action(for: .single(.key2, .tap), app: nil) == .builtin(.confirm))
        guard case .steps(let steps) = map.action(for: .single(.key2, .tap), app: cursor),
              case .shortcut(let shortcut) = steps.first else {
            Issue.record("expected a shortcut step")
            return
        }
        #expect(shortcut.modifiers == [.command])
        #expect(shortcut.keyCode == 36)
        #expect(shortcut.display == "⌘↩")
    }

    @Test
    func missingOrEmptyFileMeansDefaults() {
        #expect(KeymapFileCodec.decode(nil) == KeymapDocument())
        #expect(KeymapFileCodec.decode(Data(" \n".utf8)) == KeymapDocument())
        #expect(Keymap().action(for: .single(.key1, .hold), app: nil) == .builtin(.sayHold))
    }

    @Test
    func badRuleIsSkippedAndReportedWithItsNumber() {
        let json = """
        {"version":1,"bindings":[
          {"key":"KEY2","press":"double","action":"window.next"},
          {"key":"KEY1","press":"triple","action":"undo"},
          {"key":"KEY4","press":"tap","action":"undo"},
          {"key":"KEY2+KEY2","action":"undo"},
          {"key":"KEY1","press":"tap","action":"say.hold"},
          {"key":"KEY2","action":{"run":"rm -rf /"}},
          {"key":"KEY1+KEY3","action":"undo"},
          {"key":"KEY3+KEY1","press":"hold","action":"say.hold"}
        ]}
        """
        let document = KeymapFileCodec.decode(Data(json.utf8))
        #expect(document.problem == nil)
        #expect(document.keymap.bindings.count == 2)
        #expect(document.issues.map(\.index) == [2, 3, 4, 5, 6, 7])
        #expect(document.issues.map(\.reason) == [
            .unknownPress("triple"), .firmwareKey("KEY4"), .comboSameKey, .holdOnlyAction,
            .unknownStep("run"), .comboModifierNotAllowed("KEY1"),
        ])
    }

    @Test
    func laterRuleForTheSameSlotWins() {
        let json = """
        {"bindings":[
          {"key":"KEY2","press":"double","action":"window.next"},
          {"key":"KEY2","press":"double","action":"window.previous"}
        ]}
        """
        let document = KeymapFileCodec.decode(Data(json.utf8))
        #expect(document.keymap.action(for: .single(.key2, .double), app: nil) == .builtin(.windowPrevious))
        #expect(document.issues == [KeymapIssue(index: 1, reason: .overridden(by: 2))])
    }

    @Test
    func unreadableFileFallsBackToDefaults() {
        let broken = KeymapFileCodec.decode(Data(#"{"bindings":[{"key":"KEY2" "action":"undo"}]}"#.utf8))
        guard case .malformedJSON = broken.problem else {
            Issue.record("expected malformed JSON")
            return
        }
        #expect(broken.keymap == Keymap())
        #expect(KeymapFileCodec.decode(Data(#"{"version":2,"bindings":[]}"#.utf8)).problem == .unsupportedVersion(2))
        #expect(KeymapFileCodec.decode(Data(#"[1,2]"#.utf8)).problem == .notAKeymap)
    }

    @Test
    func writingKeepsRulesTheAppCouldNotRead() {
        let json = #"{"bindings":[{"key":"KEY1","press":"triple","action":"undo"},{"key":"KEY2","press":"double","action":"window.next"}]}"#
        let document = KeymapFileCodec.decode(Data(json.utf8))
        var map = document.keymap
        map.set(.builtin(.openSlashVibe), for: .combo(held: .key3, pressed: .key1, press: .tap), app: nil)
        let reread = KeymapFileCodec.decode(KeymapFileCodec.encode(document.replacingBindings(with: map)))
        #expect(reread.keymap.bindings.count == 2)
        #expect(reread.issues.map(\.reason) == [.unknownPress("triple")])
    }

    @Test
    func stepsRoundTrip() {
        let binding = KeymapBinding(trigger: .single(.key2, .double), app: cursor, action: .steps([
            .shortcut(KeymapShortcut("cmd+shift+k")!), .wait(0.3), .text("/review"),
            .openApp("com.apple.Notes"), .openURL(URL(string: "https://example.com/a")!),
        ]))
        let encoded = KeymapFileCodec.encode(KeymapDocument(entries: [.valid(binding)]))
        #expect(KeymapFileCodec.decode(encoded).keymap.bindings == [binding])
    }

    @Test
    func fileURLsAreNotAllowedAsOpenURL() {
        let document = KeymapFileCodec.decode(Data(#"{"bindings":[{"key":"KEY2","press":"double","action":{"openURL":"file:///etc/hosts"}}]}"#.utf8))
        #expect(document.issues.map(\.reason) == [.invalidURL("file:///etc/hosts")])
    }
}

@Suite
struct KeymapResolutionTests {
    @Test
    func appOverridesGlobalOverridesDefault() {
        var map = Keymap()
        map.set(.builtin(.windowNext), for: .single(.key2, .tap), app: nil)
        map.set(.builtin(.undo), for: .single(.key2, .tap), app: "app.a")
        #expect(map.action(for: .single(.key2, .tap), app: "app.a") == .builtin(.undo))
        #expect(map.action(for: .single(.key2, .tap), app: "app.b") == .builtin(.windowNext))
        #expect(map.action(for: .single(.key3, .tap), app: "app.a") == .builtin(.cancel))
    }

    @Test
    func fileOnlyKeepsChanges() {
        var map = Keymap()
        map.set(.builtin(.confirm), for: .single(.key2, .tap), app: nil)
        #expect(map.bindings.isEmpty)
        map.set(.builtin(.windowNext), for: .single(.key2, .double), app: nil)
        map.set(.builtin(.windowNext), for: .single(.key2, .double), app: "app.a")
        #expect(map.bindings.count == 1)
        map.set(.none, for: .single(.key2, .double), app: nil)
        #expect(map.bindings.isEmpty)
    }

    @Test
    func customizedKeysAndCombos() {
        var map = Keymap()
        #expect(map.customizedKeys(app: nil).isEmpty)
        map.set(.builtin(.openSlashVibe), for: .combo(held: .key3, pressed: .key2, press: .tap), app: nil)
        #expect(map.customizedKeys(app: nil) == [.key3, .key2])
        #expect(map.modifierKeys(app: nil) == [.key3])
        #expect(map.combos == [.combo(held: .key3, pressed: .key2, press: .tap)])
        map.set(.builtin(.windowNext), for: .single(.key1, .double), app: "app.a")
        #expect(map.customizedKeys(app: "app.a") == [.key3, .key2, .key1])
        #expect(map.customizedKeys(app: "app.b") == [.key3, .key2])
        // Combos are not preset: KEY3 and KEY2 can both be the held key; once deleted, the modifier key yields the long press.
        map.set(.builtin(.undo), for: .combo(held: .key2, pressed: .key1, press: .hold), app: nil)
        #expect(map.modifierKeys(app: nil) == [.key3, .key2])
        map.removeCombo(.combo(held: .key3, pressed: .key2, press: .tap))
        #expect(map.modifierKeys(app: nil) == [.key2])
    }

    @Test
    func overridingADefaultMovesTheCoreActionAndRestoreUndoesBoth() {
        var map = Keymap()
        let moved = map.place(.builtin(.windowNext), at: .single(.key2, .tap), app: nil)
        #expect(moved == .single(.key2, .double))
        #expect(map.action(for: .single(.key2, .double), app: nil) == .builtin(.confirm))
        #expect(map.missingCoreActions.isEmpty)

        // The core action of an existing other key is not moved.
        #expect(map.place(.builtin(.windowPrevious), at: .single(.key1, .hold), app: nil) == nil)

        map.restore(.single(.key2, .tap), app: nil)
        #expect(map.action(for: .single(.key2, .tap), app: nil) == .builtin(.confirm))
        #expect(map.action(for: .single(.key2, .double), app: nil) == .none)
        #expect(map.bindings == [KeymapBinding(trigger: .single(.key1, .hold), action: .builtin(.windowPrevious))])
    }

    @Test
    func relocationSkipsTakenSlotsAndHoldOnlyRules() {
        var map = Keymap()
        map.set(.builtin(.openSlashVibe), for: .single(.key3, .hold), app: nil)
        // KEY3 double-tap is undo and long press is taken: cancel moves to another key's double-tap.
        #expect(map.relocationSlot(for: .cancel, from: .single(.key3, .tap), app: nil) == .single(.key2, .double))
        // Speaking (hold) can only go to long press.
        #expect(map.relocationSlot(for: .sayHold, from: .single(.key1, .hold), app: nil) == .single(.key2, .hold))
    }

    @Test
    func missingCoreActionsAreReported() {
        var map = Keymap()
        #expect(map.missingCoreActions.isEmpty)
        map.set(.none, for: .single(.key3, .tap), app: nil)
        #expect(map.missingCoreActions == [.cancel])
        map.set(.none, for: .single(.key1, .tap), app: nil)
        #expect(map.missingCoreActions == [.cancel])
        map.set(.none, for: .single(.key1, .hold), app: nil)
        #expect(map.missingCoreActions == [.say, .cancel])
    }

    /// Two-way format between shortcut parsing and registration combos: string parsing, invalid input rejection, key code restored for display.
    @Test
    func shortcutParsingAndFormatting() {
        #expect(KeymapShortcut("cmd+enter")?.text == "cmd+enter")
        #expect(KeymapShortcut("Shift + CMD + K")?.text == "shift+cmd+k")
        #expect(KeymapShortcut("ctrl+alt+f5")?.keyCode == 96)
        #expect(KeymapShortcut("cmd+") == nil)
        #expect(KeymapShortcut("hyper+k") == nil)
        #expect(KeymapShortcut("cmd+😀") == nil)

        #expect(KeymapShortcut(keyCode: 36, modifiers: [.command])?.text == "cmd+enter")
        #expect(KeymapShortcut(keyCode: 40, modifiers: [.command, .shift]) == KeymapShortcut("cmd+shift+k"))
        #expect(KeymapShortcut(keyCode: 53, modifiers: [])?.display == "⎋")
        #expect(KeymapShortcut(keyCode: 0xFF, modifiers: []) == nil)
    }
}
