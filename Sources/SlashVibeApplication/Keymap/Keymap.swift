import Foundation

/// Key mapping. The settings UI and `keymap.json` are both representations of it:
/// the file records only bindings the user changed, and the default mapping is built into `Keymap.defaults`.
public enum KeymapKey: String, CaseIterable, Sendable, Hashable {
    case key1 = "KEY1", key2 = "KEY2", key3 = "KEY3"
}

public enum KeymapPress: String, CaseIterable, Sendable, Hashable {
    case tap, double, hold
}

/// An assignable slot: a single key's tap / double-tap / long-press, or a combination of "hold a modifier key, then tap / double-tap / long-press another key".
/// Combinations are not preset; users create them. A modifier key can only be KEY3 or KEY2 (KEY1's long press is push-to-talk).
/// For a key used as a combination modifier, its long press yields to the combination (`Keymap.modifierKeys`).
public enum KeymapTrigger: Hashable, Sendable {
    case single(KeymapKey, KeymapPress)
    /// While holding `held`, press `pressed` (tap / double-tap / long-press).
    case combo(held: KeymapKey, pressed: KeymapKey, press: KeymapPress)

    /// Keys that can act as "hold".
    public static let modifierCandidates: [KeymapKey] = [.key3, .key2]

    public static let singles: [KeymapTrigger] =
        [KeymapKey.key3, .key2, .key1].flatMap { key in KeymapPress.allCases.map { KeymapTrigger.single(key, $0) } }

    /// All combinations that can be created.
    public static let allCombos: [KeymapTrigger] =
        modifierCandidates.flatMap { held in
            [KeymapKey.key3, .key2, .key1].filter { $0 != held }.flatMap { pressed in
                KeymapPress.allCases.map { KeymapTrigger.combo(held: held, pressed: pressed, press: $0) }
            }
        }

    public var isCombo: Bool { if case .combo = self { true } else { false } }

    /// Slots an action can be placed in: a combination requires that the held key be a modifier key and the two keys be different.
    public var isAssignable: Bool {
        guard case .combo(let held, let pressed, _) = self else { return true }
        return held != pressed && Self.modifierCandidates.contains(held)
    }

    public var press: KeymapPress {
        switch self {
        case .single(_, let press), .combo(_, _, let press): press
        }
    }
}

/// Built-in actions. Core actions (speak, confirm, cancel, undo) remind but do not block when they have no key.
public enum KeymapBuiltin: String, CaseIterable, Sendable, Hashable {
    case sayToggle = "say.toggle"
    case sayHold = "say.hold"
    case confirm
    case cancel
    case undo
    case windowNext = "window.next"
    case windowPrevious = "window.previous"
    case openSlashVibe = "slashvibe.open"
    case none

    /// The two ways of pressing to speak are merged into one core action.
    public enum Core: CaseIterable, Sendable, Hashable { case say, confirm, cancel, undo }

    public var core: Core? {
        switch self {
        case .sayToggle, .sayHold: .say
        case .confirm: .confirm
        case .cancel: .cancel
        case .undo: .undo
        default: nil
        }
    }

    /// "Speak (hold)" needs to know when it is released, so it can only be placed on long-press (of a single key or the second key of a combination).
    public func isAllowed(on trigger: KeymapTrigger) -> Bool {
        guard self == .sayHold else { return true }
        return trigger.press == .hold
    }
}

/// One step of a key action. `script` lets users or users' agents write code directly: scripts in the local `keymap.json` run directly,
/// and when a file imported from elsewhere carries scripts, the user must review and confirm before import (`KeymapDocument.scripts`).
public enum KeymapStep: Hashable, Sendable {
    case shortcut(KeymapShortcut)
    case text(String)
    case openApp(String)
    case openURL(URL)
    case wait(Double)
    case script(KeymapScript)
}

/// A script: AppleScript, JavaScript for Automation (both via `osascript`), or zsh.
public struct KeymapScript: Hashable, Sendable {
    public enum Language: String, CaseIterable, Sendable {
        case applescript
        case javascript
        case shell
    }

    /// Per-script limit; put longer logic into a script file and call it from the shell.
    public static let maxLength = 20_000

    public let language: Language
    public let source: String

    public init(language: Language, source: String) {
        self.language = language
        self.source = source
    }
}

public enum KeymapAction: Hashable, Sendable {
    case builtin(KeymapBuiltin)
    case steps([KeymapStep])

    public static let none = KeymapAction.builtin(.none)
}

public struct KeymapBinding: Hashable, Sendable {
    public var trigger: KeymapTrigger
    /// The bundle id of the frontmost App; nil means global.
    public var app: String?
    public var action: KeymapAction

    public init(trigger: KeymapTrigger, app: String? = nil, action: KeymapAction) {
        self.trigger = trigger
        self.app = app
        self.action = action
    }
}

/// The effective mapping: per-app > global > default. For the same slot and scope, only the later entry in the file is kept.
public struct Keymap: Hashable, Sendable {
    public static let defaults: [KeymapTrigger: KeymapBuiltin] = [
        .single(.key3, .tap): .cancel,
        .single(.key3, .double): .undo,
        .single(.key2, .tap): .confirm,
        .single(.key1, .tap): .sayToggle,
        .single(.key1, .hold): .sayHold,
    ]

    public private(set) var bindings: [KeymapBinding]

    public init(bindings: [KeymapBinding] = []) {
        self.bindings = bindings
    }

    public static func defaultAction(for trigger: KeymapTrigger) -> KeymapAction {
        .builtin(defaults[trigger] ?? .none)
    }

    public func binding(for trigger: KeymapTrigger, app: String?) -> KeymapBinding? {
        bindings.last { $0.trigger == trigger && $0.app == app }
    }

    /// The result of the global layer only (excluding per-app).
    public func globalAction(for trigger: KeymapTrigger) -> KeymapAction {
        binding(for: trigger, app: nil)?.action ?? Self.defaultAction(for: trigger)
    }

    public func action(for trigger: KeymapTrigger, app: String?) -> KeymapAction {
        if let app, let binding = binding(for: trigger, app: app) { return binding.action }
        return globalAction(for: trigger)
    }

    /// Combinations that appeared in the file (global and per-app merged, in first-appearance order), including those whose action is "none", for UI display and deletion.
    public var combos: [KeymapTrigger] {
        var seen: [KeymapTrigger] = []
        for binding in bindings where binding.trigger.isCombo && !seen.contains(binding.trigger) { seen.append(binding.trigger) }
        return seen
    }

    /// Single-key slots plus the combinations created.
    public var triggers: [KeymapTrigger] { KeymapTrigger.singles + combos }

    /// Keys used as a combination modifier under a given frontmost App: their long press yields to the combination, and holding waits for another key.
    public func modifierKeys(app: String?) -> Set<KeymapKey> {
        Set(combos.compactMap { trigger in
            guard case .combo(let held, _, _) = trigger, action(for: trigger, app: app) != .none else { return nil }
            return held
        })
    }

    /// Keys that differ from the default mapping under a given frontmost App; device input takes over only these keys, and the rest go through the default path as is.
    public func customizedKeys(app: String?) -> Set<KeymapKey> {
        var keys = Set<KeymapKey>()
        for trigger in triggers where action(for: trigger, app: app) != Self.defaultAction(for: trigger) {
            switch trigger {
            case .single(let key, _): keys.insert(key)
            case .combo(let held, let pressed, _): keys.insert(held); keys.insert(pressed)
            }
        }
        return keys
    }

    /// Core actions with no key at all in the global layer.
    public var missingCoreActions: [KeymapBuiltin.Core] {
        var present = Set<KeymapBuiltin.Core>()
        for trigger in triggers {
            if case .builtin(let builtin) = globalAction(for: trigger), let core = builtin.core { present.insert(core) }
        }
        return KeymapBuiltin.Core.allCases.filter { !present.contains($0) }
    }

    /// Apps that have separate settings, in first-appearance order in the file.
    public var apps: [String] {
        var seen: [String] = []
        for binding in bindings { if let app = binding.app, !seen.contains(app) { seen.append(app) } }
        return seen
    }

    /// Set a slot. When equal to the inherited value, delete that binding: the file records only the changed parts.
    public mutating func set(_ action: KeymapAction, for trigger: KeymapTrigger, app: String?) {
        bindings.removeAll { $0.trigger == trigger && $0.app == app }
        let inherited = app == nil ? Self.defaultAction(for: trigger) : globalAction(for: trigger)
        if action != inherited { bindings.append(KeymapBinding(trigger: trigger, app: app, action: action)) }
    }

    /// When overriding a slot, the core action that was replaced and has no other key in this scope; nil if none.
    public func displacedCore(by action: KeymapAction, at trigger: KeymapTrigger, app: String?) -> KeymapBuiltin? {
        let current = self.action(for: trigger, app: app)
        guard current != action, case .builtin(let builtin) = current, builtin.core != nil else { return nil }
        // The two ways of pressing to speak count as the same core action: if one remains, do not move.
        let elsewhere = triggers.contains { other in
            guard other != trigger, case .builtin(let other) = self.action(for: other, app: app) else { return false }
            return other.core == builtin.core
        }
        return elsewhere ? nil : builtin
    }

    /// The empty slot the replaced core action is moved to: the first slot, in move order, that is "none" in this scope and allows this action.
    public func relocationSlot(for builtin: KeymapBuiltin, from trigger: KeymapTrigger, app: String?) -> KeymapTrigger? {
        let key: KeymapKey
        switch trigger {
        case .single(let k, _): key = k
        case .combo(_, let pressed, _): key = pressed
        }
        let others = [KeymapKey.key3, .key2, .key1].filter { $0 != key }
        var order: [KeymapTrigger] = [.single(key, .double)]
        if key != .key1 { order.append(.single(key, .hold)) }
        order += others.map { .single($0, .double) }
        order += [.single(.key2, .hold), .single(.key3, .hold)]
        if key != .key3 { order.append(.combo(held: .key3, pressed: key, press: .tap)) }
        order += KeymapTrigger.allCombos
        let modifiers = modifierKeys(app: app)
        return order.first { slot in
            guard slot != trigger, action(for: slot, app: app) == .none, builtin.isAllowed(on: slot) else { return false }
            if case .single(let k, .hold) = slot, modifiers.contains(k) { return false }
            return true
        }
    }

    /// Place an action into a slot; if the replaced core action has no other key in this scope, it is moved to an empty slot. Returns the slot it was moved to.
    @discardableResult
    public mutating func place(_ action: KeymapAction, at trigger: KeymapTrigger, app: String?) -> KeymapTrigger? {
        let displaced = displacedCore(by: action, at: trigger, app: app)
        let slot = displaced.flatMap { relocationSlot(for: $0, from: trigger, app: app) }
        set(action, for: trigger, app: app)
        if let displaced, let slot { set(.builtin(displaced), for: slot, app: app) }
        return slot
    }

    /// Single-slot restore: this slot returns to the inherited value; if its default core action was moved to a slot that is empty by default, those moved ones are also cleared.
    public mutating func restore(_ trigger: KeymapTrigger, app: String?) {
        bindings.removeAll { $0.trigger == trigger && $0.app == app }
        guard case .builtin(let original) = (app == nil ? Self.defaultAction(for: trigger) : globalAction(for: trigger)),
              original.core != nil else { return }
        bindings.removeAll { binding in
            binding.app == app && binding.trigger != trigger && binding.action == .builtin(original)
                && Self.defaultAction(for: binding.trigger) == .none
        }
    }

    /// Delete a combination (all scopes).
    public mutating func removeCombo(_ trigger: KeymapTrigger) {
        bindings.removeAll { $0.trigger == trigger }
    }

    public mutating func removeApp(_ app: String) {
        bindings.removeAll { $0.app == app }
    }
}
