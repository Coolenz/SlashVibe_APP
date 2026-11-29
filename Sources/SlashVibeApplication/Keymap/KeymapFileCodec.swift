import Foundation

/// Why a rule in `keymap.json` did not take effect. `index` starts at 1 and corresponds to which entry in `bindings` it is.
public struct KeymapIssue: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        case notAnObject
        case missingKey
        /// The joystick and KEY4 are controlled by the firmware; writing them has no effect.
        case firmwareKey(String)
        case unknownKey(String)
        case unknownPress(String)
        /// The two keys of the combination are the same.
        case comboSameKey
        /// KEY1 cannot be the "hold" key (its long press is push-to-talk).
        case comboModifierNotAllowed(String)
        case missingAction
        case unknownAction(String)
        case holdOnlyAction
        case unknownStep(String)
        case invalidShortcut(String)
        case invalidURL(String)
        case invalidWait
        case emptyValue(String)
        case scriptTooLong
        case invalidApp
        /// There is another rule after this one at the same position and scope; this one is overridden.
        case overridden(by: Int)
    }

    public let index: Int
    public let reason: Reason

    public init(index: Int, reason: Reason) {
        self.index = index
        self.reason = reason
    }
}

/// The reason when the whole file cannot be read; in that case all keys use the default mapping.
public enum KeymapFileProblem: Hashable, Sendable {
    case malformedJSON(String)
    case notAKeymap
    case unsupportedVersion(Int)
}

/// The result of reading the file once. Incorrectly written rules are kept as is in `entries`, so UI changes written back do not drop them.
public struct KeymapDocument: Hashable, Sendable {
    public enum Entry: Hashable, Sendable {
        case valid(KeymapBinding)
        case invalid(raw: Data, issue: KeymapIssue)
    }

    public var entries: [Entry]
    public var problem: KeymapFileProblem?

    public init(entries: [Entry] = [], problem: KeymapFileProblem? = nil) {
        self.entries = entries
        self.problem = problem
    }

    public var keymap: Keymap {
        guard problem == nil else { return Keymap() }
        return Keymap(bindings: entries.compactMap { if case .valid(let binding) = $0 { binding } else { nil } })
    }

    /// All script steps in the file (in order of appearance); shown to the user before import.
    public var scripts: [KeymapScript] {
        entries.flatMap { entry -> [KeymapScript] in
            guard case .valid(let binding) = entry, case .steps(let steps) = binding.action else { return [] }
            return steps.compactMap { if case .script(let script) = $0 { script } else { nil } }
        }
    }

    public var issues: [KeymapIssue] {
        var issues = entries.compactMap { if case .invalid(_, let issue) = $0 { issue } else { nil } }
        var lastIndexForSlot: [KeymapSlot: Int] = [:]
        for (offset, entry) in entries.enumerated() {
            guard case .valid(let binding) = entry else { continue }
            let slot = KeymapSlot(trigger: binding.trigger, app: binding.app)
            if let earlier = lastIndexForSlot[slot] { issues.append(KeymapIssue(index: earlier + 1, reason: .overridden(by: offset + 1))) }
            lastIndexForSlot[slot] = offset
        }
        return issues.sorted { $0.index < $1.index }
    }

    /// Replace the valid entries with the new effective mapping; incorrectly written entries are kept after their original relative positions.
    public func replacingBindings(with keymap: Keymap) -> KeymapDocument {
        let invalid = entries.filter { if case .invalid = $0 { true } else { false } }
        return KeymapDocument(entries: keymap.bindings.map { .valid($0) } + invalid, problem: nil)
    }
}

private struct KeymapSlot: Hashable {
    let trigger: KeymapTrigger
    let app: String?
}

public enum KeymapFileCodec {
    public static let version = 1

    /// A nonexistent file (nil) is equivalent to an empty mapping.
    public static func decode(_ data: Data?) -> KeymapDocument {
        guard let data, !data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) else {
            return KeymapDocument()
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            let detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
            return KeymapDocument(problem: .malformedJSON(detail))
        }
        guard let root = object as? [String: Any], let list = root["bindings"] as? [Any] else {
            return KeymapDocument(problem: .notAKeymap)
        }
        if let version = root["version"] as? Int, version != Self.version {
            return KeymapDocument(problem: .unsupportedVersion(version))
        }
        let entries = list.enumerated().map { offset, item -> KeymapDocument.Entry in
            switch parseBinding(item) {
            case .success(let binding): return .valid(binding)
            case .failure(let failure):
                let raw = (try? JSONSerialization.data(withJSONObject: item, options: [.fragmentsAllowed])) ?? Data("null".utf8)
                return .invalid(raw: raw, issue: KeymapIssue(index: offset + 1, reason: failure.reason))
            }
        }
        return KeymapDocument(entries: entries)
    }

    public static func encode(_ document: KeymapDocument) -> Data {
        let items: [Any] = document.entries.map { entry in
            switch entry {
            case .valid(let binding): encodeBinding(binding)
            case .invalid(let raw, _): (try? JSONSerialization.jsonObject(with: raw, options: [.fragmentsAllowed])) ?? NSNull()
            }
        }
        let root: [String: Any] = ["version": version, "bindings": items]
        // Sorting key names makes the written file stable, so the diff is minimal when the UI writes back after the user hand-edits.
        let data = (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return data + Data("\n".utf8)
    }

    // MARK: - Rules

    private struct Failure: Error { let reason: KeymapIssue.Reason }

    private static func parseBinding(_ item: Any) -> Result<KeymapBinding, Failure> {
        guard let object = item as? [String: Any] else { return .failure(Failure(reason: .notAnObject)) }
        guard let keyText = object["key"] as? String else { return .failure(Failure(reason: .missingKey)) }
        let trigger: KeymapTrigger
        switch parseTrigger(keyText.trimmingCharacters(in: .whitespaces).uppercased(), press: object["press"]) {
        case .success(let value): trigger = value
        case .failure(let failure): return .failure(failure)
        }
        var app: String?
        if let when = object["when"] {
            guard let when = when as? [String: Any], let value = when["app"] as? String,
                  !value.trimmingCharacters(in: .whitespaces).isEmpty else { return .failure(Failure(reason: .invalidApp)) }
            app = value.trimmingCharacters(in: .whitespaces)
        }
        guard let rawAction = object["action"] else { return .failure(Failure(reason: .missingAction)) }
        switch parseAction(rawAction) {
        case .success(let action):
            if case .builtin(let builtin) = action, !builtin.isAllowed(on: trigger) { return .failure(Failure(reason: .holdOnlyAction)) }
            return .success(KeymapBinding(trigger: trigger, app: app, action: action))
        case .failure(let failure):
            return .failure(failure)
        }
    }

    private static func parseTrigger(_ key: String, press rawPress: Any?) -> Result<KeymapTrigger, Failure> {
        let parts = key.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2 {
            guard let held = KeymapKey(rawValue: parts[0]), let pressed = KeymapKey(rawValue: parts[1]) else {
                return .failure(Failure(reason: firmwareKey(parts) ?? .unknownKey(key)))
            }
            guard held != pressed else { return .failure(Failure(reason: .comboSameKey)) }
            guard KeymapTrigger.modifierCandidates.contains(held) else {
                return .failure(Failure(reason: .comboModifierNotAllowed(held.rawValue)))
            }
            var press = KeymapPress.tap
            if let rawPress {
                guard let text = rawPress as? String, let value = KeymapPress(rawValue: text.lowercased()) else {
                    return .failure(Failure(reason: .unknownPress("\(rawPress)")))
                }
                press = value
            }
            return .success(.combo(held: held, pressed: pressed, press: press))
        }
        guard parts.count == 1, let single = KeymapKey(rawValue: key) else {
            return .failure(Failure(reason: firmwareKey(parts) ?? .unknownKey(key)))
        }
        let press: KeymapPress
        if let rawPress {
            guard let text = rawPress as? String, let value = KeymapPress(rawValue: text.lowercased()) else {
                return .failure(Failure(reason: .unknownPress("\(rawPress)")))
            }
            press = value
        } else {
            press = .tap
        }
        return .success(.single(single, press))
    }

    private static func firmwareKey(_ parts: [String]) -> KeymapIssue.Reason? {
        let firmware = ["KEY4", "JOYSTICK", "UP", "DOWN", "LEFT", "RIGHT"]
        return parts.first(where: { part in firmware.contains { part.hasPrefix($0) } }).map { .firmwareKey($0) }
    }

    private static func parseAction(_ raw: Any) -> Result<KeymapAction, Failure> {
        if let text = raw as? String {
            guard let builtin = KeymapBuiltin(rawValue: text) else { return .failure(Failure(reason: .unknownAction(text))) }
            return .success(.builtin(builtin))
        }
        let rawSteps: [Any] = (raw as? [Any]) ?? [raw]
        guard !rawSteps.isEmpty else { return .failure(Failure(reason: .missingAction)) }
        var steps: [KeymapStep] = []
        for rawStep in rawSteps {
            switch parseStep(rawStep) {
            case .success(let step): steps.append(step)
            case .failure(let failure): return .failure(failure)
            }
        }
        return .success(.steps(steps))
    }

    private static func parseStep(_ raw: Any) -> Result<KeymapStep, Failure> {
        guard let object = raw as? [String: Any], object.count == 1, let (name, value) = object.first else {
            return .failure(Failure(reason: .unknownStep("\(raw)")))
        }
        if name == "wait" {
            guard let seconds = (value as? NSNumber)?.doubleValue, seconds >= 0, seconds <= 10 else {
                return .failure(Failure(reason: .invalidWait))
            }
            return .success(.wait(seconds))
        }
        guard let text = value as? String else { return .failure(Failure(reason: .emptyValue(name))) }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let language = KeymapScript.Language(rawValue: name) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(Failure(reason: .emptyValue(name))) }
            guard text.count <= KeymapScript.maxLength else { return .failure(Failure(reason: .scriptTooLong)) }
            return .success(.script(KeymapScript(language: language, source: text)))
        }
        switch name {
        case "shortcut":
            guard let shortcut = KeymapShortcut(trimmed) else { return .failure(Failure(reason: .invalidShortcut(text))) }
            return .success(.shortcut(shortcut))
        case "text":
            guard !text.isEmpty else { return .failure(Failure(reason: .emptyValue(name))) }
            return .success(.text(text))
        case "openApp":
            guard !trimmed.isEmpty else { return .failure(Failure(reason: .emptyValue(name))) }
            return .success(.openApp(trimmed))
        case "openURL":
            guard let url = URL(string: trimmed), let scheme = url.scheme, !scheme.isEmpty,
                  !["file"].contains(scheme.lowercased()) else { return .failure(Failure(reason: .invalidURL(text))) }
            return .success(.openURL(url))
        default:
            return .failure(Failure(reason: .unknownStep(name)))
        }
    }

    private static func encodeBinding(_ binding: KeymapBinding) -> [String: Any] {
        var object: [String: Any] = [:]
        switch binding.trigger {
        case .single(let key, let press):
            object["key"] = key.rawValue
            object["press"] = press.rawValue
        case .combo(let held, let pressed, let press):
            object["key"] = "\(held.rawValue)+\(pressed.rawValue)"
            if press != .tap { object["press"] = press.rawValue }
        }
        if let app = binding.app { object["when"] = ["app": app] }
        switch binding.action {
        case .builtin(let builtin):
            object["action"] = builtin.rawValue
        case .steps(let steps):
            let encoded = steps.map(encodeStep)
            object["action"] = encoded.count == 1 ? encoded[0] : encoded
        }
        return object
    }

    private static func encodeStep(_ step: KeymapStep) -> [String: Any] {
        switch step {
        case .shortcut(let shortcut): ["shortcut": shortcut.text]
        case .text(let text): ["text": text]
        case .openApp(let app): ["openApp": app]
        case .openURL(let url): ["openURL": url.absoluteString]
        case .wait(let seconds): ["wait": seconds]
        case .script(let script): [script.language.rawValue: script.source]
        }
    }
}
