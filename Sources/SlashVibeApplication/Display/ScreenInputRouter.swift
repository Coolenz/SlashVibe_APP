import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
final class ScreenInputRouter {
    private let handler: @MainActor (PhysicalControlEventKind, ScreenInputEvent?) -> Void
    private let newConversationChordHandler: (@MainActor (Bool) -> Void)?
    private var key2Held: ScreenInputEvent?
    private var key1Held = false
    private var pendingKey1: ScreenInputEvent?
    private var key1DecisionTask: Task<Void, Never>?
    private var chordLatched = false
    private var key2Consumed = false
    private var pushToTalkActive = false
    private var lastPushToTalkInput: ScreenInputEvent?
    private var lastKey2Down: ScreenInputEvent?
    private var lastKey3Down: ScreenInputEvent?
    private var key3Held: ScreenInputEvent?
    private let key3DoubleClickHandler: @MainActor () -> Void
    private let key3SleepClock: any SleepClock
    private lazy var key3Gesture = Button3GestureCoordinator(clock: key3SleepClock,
        singleClick: { [weak self] in
            guard let self else { return }
            self.handler(.dismissSelected, self.pendingKey3Input)
            self.pendingKey3Input = nil
        }, doubleClick: { [weak self] in
            self?.pendingKey3Input = nil
            self?.key3DoubleClickHandler()
        })
    private var pendingKey3Input: ScreenInputEvent?

    init(key3DoubleClickHandler: @escaping @MainActor () -> Void = {},
         key3SleepClock: any SleepClock = ContinuousSleepClock(),
         handler: @escaping @MainActor (PhysicalControlEventKind) -> Void) {
        self.handler = { kind, _ in handler(kind) }
        self.newConversationChordHandler = nil
        self.key3DoubleClickHandler = key3DoubleClickHandler
        self.key3SleepClock = key3SleepClock
    }

    init(contextualHandler: @escaping @MainActor (PhysicalControlEventKind, ScreenInputEvent?) -> Void,
         newConversationChordHandler: (@MainActor (Bool) -> Void)? = nil,
         key3DoubleClickHandler: @escaping @MainActor () -> Void = {},
         key3SleepClock: any SleepClock = ContinuousSleepClock()) {
        self.handler = contextualHandler
        self.newConversationChordHandler = newConversationChordHandler
        self.key3DoubleClickHandler = key3DoubleClickHandler
        self.key3SleepClock = key3SleepClock
    }

    deinit {
        key1DecisionTask?.cancel()
    }

    func handle(_ input: ScreenInputEvent) {
        if newConversationChordHandler != nil, handleChord(input) { return }
        switch input.kind {
        case .key1Down where input != lastPushToTalkInput:
            lastPushToTalkInput = input
            pushToTalkActive = true
            handler(.pushToTalkPressed, input)
        case .key1Up where input != lastPushToTalkInput && pushToTalkActive:
            lastPushToTalkInput = input
            pushToTalkActive = false
            handler(.pushToTalkReleased, input)
        case .key2Down where input != lastKey2Down:
            lastKey2Down = input
            handler(.pressSecondary, input)
        case .key3Down where key3Held == nil && input != lastKey3Down:
            lastKey3Down = input
            key3Held = input
            pendingKey3Input = input
            key3Gesture.press()
        case .key3Up:
            guard let down = key3Held else { return }
            let elapsed = input.sampleMilliseconds &- down.sampleMilliseconds
            guard elapsed < UInt32.max / 2 else { return }
            key3Held = nil
            key3Gesture.release()
        case .key3Down, .key2Down, .key2Up, .key1Down, .key1Up:
            break
        }
    }

    // KEY1 records, KEY2 sends, KEY3 cancels; physical key numbering stays unchanged.
    // KEY2 as a modifier defers sending until release; KEY1 reserves a judgment window for the record+send combination.
    // Once a combination is established, the single-key actions of both keys are swallowed, and can trigger again only after full release.
    private func handleChord(_ input: ScreenInputEvent) -> Bool {
        switch input.kind {
        case .key2Down:
            guard key2Held == nil, input != lastKey2Down else { return true }
            lastKey2Down = input
            key2Held = input
            key2Consumed = chordLatched
            if key1Held, pendingKey1 != nil, !chordLatched {
                key1DecisionTask?.cancel()
                key1DecisionTask = nil
                pendingKey1 = nil
                key2Consumed = true
                chordLatched = true
                newConversationChordHandler?(true)
            }
            return true
        case .key2Up:
            guard let down = key2Held else { return true }
            key2Held = nil
            if !key2Consumed && !chordLatched { handler(.pressSecondary, down) }
            if !key1Held && chordLatched {
                chordLatched = false
                newConversationChordHandler?(false)
            }
            return true
        case .key1Down:
            guard !key1Held else { return true }
            key1Held = true
            if chordLatched { return true }
            if key2Held != nil {
                key2Consumed = true
                chordLatched = true
                newConversationChordHandler?(true)
                return true
            }
            // Leave an event-ordering window for simultaneous key presses; ordinary dictation must not start first and preempt the combination recording.
            pendingKey1 = input
            key1DecisionTask?.cancel()
            key1DecisionTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                self?.flushPendingKey1()
            }
            return true
        case .key1Up:
            guard key1Held else { return true }
            key1Held = false
            if chordLatched {
                if key2Held == nil {
                    chordLatched = false
                    newConversationChordHandler?(false)
                }
                return true
            }
            flushPendingKey1()
            return false
        case .key3Down:
            // The cancel key also revokes a Key2 confirmation not yet released, to avoid a late confirmation after cancel.
            if key2Held != nil { key2Consumed = true }
            key1DecisionTask?.cancel()
            key1DecisionTask = nil
            pendingKey1 = nil
            return false
        case .key3Up:
            return false
        }
    }

    /// The action already decided by the key mapping is handled in its original context (see `KeymapInputGate`).
    func dispatch(_ kind: PhysicalControlEventKind, input: ScreenInputEvent?) {
        switch kind {
        case .pushToTalkPressed:
            pushToTalkActive = true
        case .pushToTalkReleased:
            guard pushToTalkActive else { return }
            pushToTalkActive = false
        default:
            break
        }
        handler(kind, input)
    }

    func undo() {
        key3DoubleClickHandler()
    }

    private func flushPendingKey1() {
        key1DecisionTask?.cancel()
        key1DecisionTask = nil
        guard let input = pendingKey1 else { return }
        pendingKey1 = nil
        guard input != lastPushToTalkInput else { return }
        lastPushToTalkInput = input
        pushToTalkActive = true
        handler(.pushToTalkPressed, input)
    }

    func reset() {
        key3Gesture.reset()
        pendingKey3Input = nil
        key3Held = nil
        key1DecisionTask?.cancel()
        key1DecisionTask = nil
        pendingKey1 = nil
        if chordLatched { newConversationChordHandler?(false) }
        if pushToTalkActive {
            pushToTalkActive = false
            handler(.pushToTalkReleased, nil)
        }
        key2Held = nil
        key1Held = false
        chordLatched = false
        key2Consumed = false
        lastPushToTalkInput = nil
        lastKey2Down = nil
        lastKey3Down = nil
    }
}
