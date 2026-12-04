import SlashVibeDomain
import SlashVibeDeviceProtocols

/// The mapping layer before a device key enters `ScreenInputRouter`.
///
/// Takes over only keys that differ from the default mapping under the current foreground app; keys that were not changed are handed to the router as is, with behavior exactly the same as when there is no mapping file.
/// For a taken-over key it decides here click / double-click / long press and the user-created "hold a modifier key + click / double-click / long press another key", then converts the result into the router's original events,
/// so "confirm, cancel, speak" on pages such as Session, To-do, and Meeting still go through the original context handling.
@MainActor
final class KeymapInputGate {
    enum Output: Equatable {
        /// Handed to the router as is.
        case forward(ScreenInputEvent)
        /// Executed as the router's semantic events (speak, confirm, cancel).
        case dispatch(PhysicalControlEventKind, ScreenInputEvent?)
        case undo
        /// Actions that do not go through the router: switch window, open SlashVibe, step string.
        case perform(KeymapAction)
    }

    static let doublePressWindow: Duration = .milliseconds(300)
    static let holdThreshold: Duration = .milliseconds(400)

    private struct Gesture {
        let down: ScreenInputEvent
        /// The modifier key held at the time of the press: this press is the combination "hold the modifier + this key".
        var modifier: KeymapKey?
        var holdFired = false
        var streamingHold = false
        /// The second tap of a double-click: does nothing on release.
        var consumed = false
    }

    private struct PendingTap {
        let down: ScreenInputEvent
        let up: ScreenInputEvent
        let modifier: KeymapKey?
        let action: KeymapAction
        let task: Task<Void, Never>
    }

    /// The basis for judgment fixed during one key interaction (taken when the first key is pressed).
    private struct Context {
        let keymap: Keymap
        let app: String?
        /// The device screen is stopped on a page that handles confirm and cancel itself (session detail): per-app settings change only the effect on the computer and do not replace these actions.
        let screenOwnsCoreActions: Bool
        /// Recording in progress: only speak, confirm, and cancel are executed, and other custom actions are not.
        let voiceActive: Bool

        func action(for trigger: KeymapTrigger) -> KeymapAction {
            var action = keymap.action(for: trigger, app: app)
            if app != nil, screenOwnsCoreActions,
               case .builtin(let global) = keymap.globalAction(for: trigger), global.core != nil {
                action = .builtin(global)
            }
            if voiceActive {
                guard case .builtin(let builtin) = action,
                      [.sayToggle, .sayHold, .confirm, .cancel].contains(builtin) else { return .none }
            }
            return action
        }

        func trigger(_ key: KeymapKey, _ press: KeymapPress, modifier: KeymapKey?) -> KeymapTrigger {
            modifier.map { .combo(held: $0, pressed: key, press: press) } ?? .single(key, press)
        }
    }

    private let keymap: @MainActor () -> Keymap
    private let frontmostApp: @MainActor () -> String?
    private let screenOwnsCoreActions: @MainActor () -> Bool
    private let voiceActive: @MainActor () -> Bool
    private let clock: any SleepClock
    private let emit: @MainActor (Output) -> Void

    private var context: Context?
    private var gestures: [KeymapKey: Gesture] = [:]
    private var forwarding = Set<KeymapKey>()
    private var pendingTaps: [KeymapKey: PendingTap] = [:]
    private var holdTasks: [KeymapKey: Task<Void, Never>] = [:]
    /// Keys that have already served as a combination modifier during this hold: they no longer trigger their own click on release.
    private var comboModifiersUsed = Set<KeymapKey>()

    init(keymap: @escaping @MainActor () -> Keymap,
         frontmostApp: @escaping @MainActor () -> String?,
         screenOwnsCoreActions: @escaping @MainActor () -> Bool = { false },
         voiceActive: @escaping @MainActor () -> Bool = { false },
         clock: any SleepClock = ContinuousSleepClock(),
         emit: @escaping @MainActor (Output) -> Void) {
        self.keymap = keymap
        self.frontmostApp = frontmostApp
        self.screenOwnsCoreActions = screenOwnsCoreActions
        self.voiceActive = voiceActive
        self.clock = clock
        self.emit = emit
    }

    func handle(_ input: ScreenInputEvent) {
        let (key, isDown) = Self.decompose(input.kind)
        let context = currentContext()
        if isDown { keyDown(key, input, context) } else { keyUp(key, input, context) }
        releaseContextIfIdle()
    }

    func reset() {
        for (_, pending) in pendingTaps { pending.task.cancel() }
        for (_, task) in holdTasks { task.cancel() }
        if gestures.values.contains(where: \.streamingHold) { emit(.dispatch(.pushToTalkReleased, nil)) }
        pendingTaps = [:]
        holdTasks = [:]
        gestures = [:]
        forwarding = []
        comboModifiersUsed = []
        context = nil
    }

    // MARK: - Press and release

    private func keyDown(_ key: KeymapKey, _ input: ScreenInputEvent, _ context: Context) {
        guard gestures[key] == nil, !forwarding.contains(key) else { return }
        let modifiers = context.keymap.modifierKeys(app: context.app)
        // Another modifier key is held and "hold it + this key" has an action: this press is the combination.
        let modifier = gestures.first { held, gesture in
            held != key && modifiers.contains(held) && gesture.modifier == nil && !gesture.consumed && !gesture.holdFired
                && KeymapPress.allCases.contains { context.action(for: .combo(held: held, pressed: key, press: $0)) != .none }
        }?.key
        if modifier == nil, !context.keymap.customizedKeys(app: context.app).contains(key) {
            forwarding.insert(key)
            emit(.forward(input))
            return
        }
        if let modifier { comboModifiersUsed.insert(modifier) } else { comboModifiersUsed.remove(key) }
        if let pending = pendingTaps.removeValue(forKey: key) {
            pending.task.cancel()
            if pending.modifier == modifier {
                gestures[key] = Gesture(down: input, modifier: modifier, consumed: true)
                run(context.action(for: context.trigger(key, .double, modifier: modifier)), down: input, up: nil)
                return
            }
            // The previous click belongs to a different way of pressing: execute it first.
            run(pending.action, down: pending.down, up: pending.up)
        }
        gestures[key] = Gesture(down: input, modifier: modifier)
        // A modifier key's long press yields to the combination: while held it waits for the other key and does not start the long-press timer.
        if modifier == nil, modifiers.contains(key) { return }
        let hold = context.action(for: context.trigger(key, .hold, modifier: modifier))
        guard hold != .none else { return }
        holdTasks[key] = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.holdThreshold) } catch { return }
            self?.holdElapsed(key, down: input, action: hold)
        }
    }

    private func keyUp(_ key: KeymapKey, _ input: ScreenInputEvent, _ context: Context) {
        if forwarding.remove(key) != nil {
            emit(.forward(input))
            return
        }
        guard let gesture = gestures.removeValue(forKey: key) else { return }
        holdTasks.removeValue(forKey: key)?.cancel()
        if gesture.consumed { return }
        if gesture.holdFired {
            if gesture.streamingHold { emit(.dispatch(.pushToTalkReleased, input)) }
            return
        }
        if gesture.modifier == nil, comboModifiersUsed.remove(key) != nil { return }
        let modifier = gesture.modifier
        let tap = context.action(for: context.trigger(key, .tap, modifier: modifier))
        guard context.action(for: context.trigger(key, .double, modifier: modifier)) != .none else {
            run(tap, down: gesture.down, up: input)
            return
        }
        let down = gesture.down
        let task = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.doublePressWindow) } catch { return }
            self?.doubleWindowElapsed(key, down: down)
        }
        pendingTaps[key] = PendingTap(down: down, up: input, modifier: modifier, action: tap, task: task)
    }

    private func holdElapsed(_ key: KeymapKey, down: ScreenInputEvent, action: KeymapAction) {
        guard var gesture = gestures[key], gesture.down == down, !gesture.holdFired else { return }
        holdTasks[key] = nil
        gesture.holdFired = true
        if action == .builtin(.sayHold) {
            gesture.streamingHold = true
            emit(.dispatch(.pushToTalkPressed, down))
        } else {
            run(action, down: down, up: nil)
        }
        gestures[key] = gesture
    }

    private func doubleWindowElapsed(_ key: KeymapKey, down: ScreenInputEvent) {
        guard let pending = pendingTaps[key], pending.down == down else { return }
        pendingTaps[key] = nil
        run(pending.action, down: pending.down, up: pending.up)
        releaseContextIfIdle()
    }

    private func releaseContextIfIdle() {
        if gestures.isEmpty && forwarding.isEmpty && pendingTaps.isEmpty && holdTasks.isEmpty { context = nil }
    }

    // MARK: - Execution

    private func run(_ action: KeymapAction, down: ScreenInputEvent, up: ScreenInputEvent?) {
        guard case .builtin(let builtin) = action else {
            emit(.perform(action))
            return
        }
        switch builtin {
        case .sayToggle, .sayHold:
            emit(.dispatch(.pushToTalkPressed, down))
            emit(.dispatch(.pushToTalkReleased, up ?? down))
        case .confirm:
            emit(.dispatch(.pressSecondary, down))
        case .cancel:
            emit(.dispatch(.dismissSelected, down))
        case .undo:
            emit(.undo)
        case .none:
            break
        case .windowNext, .windowPrevious, .openSlashVibe:
            emit(.perform(action))
        }
    }

    private func currentContext() -> Context {
        if let context { return context }
        let fresh = Context(keymap: keymap(), app: frontmostApp(),
                            screenOwnsCoreActions: screenOwnsCoreActions(), voiceActive: voiceActive())
        context = fresh
        return fresh
    }

    private static func decompose(_ kind: ScreenPhysicalInputKind) -> (KeymapKey, Bool) {
        switch kind {
        case .key1Down: (.key1, true)
        case .key1Up: (.key1, false)
        case .key2Down: (.key2, true)
        case .key2Up: (.key2, false)
        case .key3Down: (.key3, true)
        case .key3Up: (.key3, false)
        }
    }
}
