import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Tracking of device input state. The device reports only the complete physical state, and key edges are computed from the difference of two adjacent states;
/// while held, the device no longer reports, and release and re-center are each a state change.
struct CDCInputState {
    /// KEY1–3 are keys consumed by the host or plugins; KEY4 is the host's display source switch key and only produces
    /// `sourceSwitchRequested`; it does not enter key mapping.
    private static let handledKeys: [USBInputReport.Keys] = [.key1, .key2, .key3]

    private var keys: USBInputReport.Keys = []
    private var direction = ScreenJoystickDirection.center
    private var hostScroll: USBInputReport.HostScroll = .none
    /// After the same binding resumes from USB suspend, there is no baseline before the first change.
    private var isEstablished = false
    private var nextSequence: UInt8 = 0

    /// Returns the inbound events this report produces, in the order press, release, joystick direction, host scroll.
    mutating func consume(_ report: USBInputReport) -> [ScreenInboundEvent] {
        switch report.kind {
        case .sourceLost:
            return reestablish(keys: [], direction: .center, report: report)
        case .baseline:
            // When the device gives a baseline it also cancelled scrolling.
            return reestablish(keys: report.keys, direction: report.direction, report: report)
        case .change:
            break
        }
        var events: [ScreenInboundEvent] = []
        if report.pressed.contains(.key4) {
            events.append(.sourceSwitchRequested(sampledMilliseconds: report.sampleMilliseconds))
        }
        // When there is no previous state to compare, only a new press marked by the device counts as a press; other held keys were pressed before this report.
        let pressed = isEstablished ? report.keys.subtracting(keys) : report.pressed
        let released = isEstablished ? keys.subtracting(report.keys) : []
        // Press first, then release: a key released in the same state must not take effect ahead of a key pressed, e.g. the cancel key must hold down the release of the send key.
        for key in Self.handledKeys where pressed.contains(key) {
            events.append(.physicalInput(ScreenInputEvent(
                kind: Self.kind(key, isDown: true),
                sequence: takeSequence(),
                sampleMilliseconds: report.sampleMilliseconds,
                target: key == .key1 && report.targeted.contains(.key1) ? report.keyTarget : nil,
                // A candidate follows only the KEY1 press that produced it; the device guarantees a candidate always carries a key target.
                otherCandidate: key == .key1 ? report.otherCandidate : nil)))
        }
        for key in Self.handledKeys where released.contains(key) {
            events.append(.physicalInput(ScreenInputEvent(
                kind: Self.kind(key, isDown: false),
                sequence: takeSequence(),
                sampleMilliseconds: report.sampleMilliseconds)))
        }
        keys = report.keys
        if !isEstablished || direction != report.direction {
            events.append(.joystickDirection(ScreenJoystickChange(
                direction: report.direction, sampleMilliseconds: report.sampleMilliseconds)))
        }
        direction = report.direction
        // With no previous state to compare, the host's scroll state also has nothing to compare against, so the first change always carries out the scroll request.
        if !isEstablished || hostScroll != report.hostScroll {
            events.append(.hostScroll(HostScrollDirective(direction: report.hostScroll, target: report.scrollTarget)))
        }
        hostScroll = report.hostScroll
        isEstablished = true
        return events
    }

    /// Baseline and source invalidation void the previous state. If there was a held key, a deflected direction, or an in-progress scroll, notify the upper layer to clean up: that is not the user letting go.
    private mutating func reestablish(
        keys: USBInputReport.Keys,
        direction: ScreenJoystickDirection,
        report: USBInputReport
    ) -> [ScreenInboundEvent] {
        let hadSustainedInput = isEstablished
            && (!self.keys.isEmpty || self.direction != .center || hostScroll != .none)
        self.keys = keys
        self.direction = direction
        hostScroll = .none
        isEstablished = true
        return hadSustainedInput ? [.inputStateInvalidated] : []
    }

    private static func kind(_ key: USBInputReport.Keys, isDown: Bool) -> ScreenPhysicalInputKind {
        switch (key, isDown) {
        case (.key1, true): .key1Down
        case (.key1, false): .key1Up
        case (.key2, true): .key2Down
        case (.key2, false): .key2Up
        case (_, true): .key3Down
        case (_, false): .key3Up
        }
    }

    private mutating func takeSequence() -> UInt8 {
        defer { nextSequence &+= 1 }
        return nextSequence
    }
}

/// Fan-out of inbound events, plus tracking of device input state and de-duplication of user actions.
/// Publishing happens on the transport's read loop, and subscription registers when the coordinator starts; both go through this type's lock,
/// and input state is also changed only under this lock.
final class CDCInboundChannel: @unchecked Sendable {
    private struct UserActionKey: Hashable {
        let kind: ScreenSemanticInteractionActionKind
        let operationNumber: UInt32
        let taskID: UInt64

        init(_ action: ScreenSemanticInteractionAction) {
            kind = action.kind
            operationNumber = action.operationNumber
            taskID = action.taskID
        }
    }

    /// The most recent several user actions remembered within one connection generation; the device does not resend the same one after a long gap.
    private static let userActionHistoryLimit = 32

    /// Subscribe to the inbound event stream: each call returns a new independent stream (cancelling the consuming task ends only its own subscription,
    /// and the coordinator re-subscribes every stop → start round). Events are transient signals, with no snapshot replay.
    func makeEventsStream() -> AsyncStream<ScreenInboundObservation> {
        lock.lock()
        defer { lock.unlock() }
        return fanout.subscribeLocked(replay: [], bufferingPolicy: .bufferingNewest(historyLimit),
                                      admissionCapacity: historyLimit)
    }

    private let lock = NSLock()
    private let fanout: StreamFanout<ScreenInboundObservation>
    private let historyLimit: Int
    private var inputState = CDCInputState()
    /// Where device input goes: during the dashboard it goes to host inbound events, during streaming it is handed to the plugin; event numbers and input generations are also assigned by it.
    private var inputDispatch = DeviceInputDispatch()
    private var seenUserActions: Set<UserActionKey> = []
    private var userActionOrder: [UserActionKey] = []

    init(historyLimit: Int) {
        precondition(historyLimit > 0)
        self.historyLimit = historyLimit
        self.fanout = StreamFanout(lock: lock)
    }

    /// Device input state report: interpreted into key edges, joystick direction, and host scroll requests, then published.
    func publish(_ report: USBInputReport, binding: CDCSessionBinding) {
        publish(report, binding: binding, streaming: false, pluginInput: { _ in })
    }

    /// `streaming` true means the device is currently showing the plugin picture. Event destination, event number, and input generation follow
    /// the rules of `DeviceInputDispatch`; those handed to the plugin are sent out via `pluginInput`.
    func publish(
        _ report: USBInputReport,
        binding: CDCSessionBinding,
        streaming: Bool,
        pluginInput: (DevicePluginDisplayInputEvent) -> Void
    ) {
        lock.withLock {
            for event in inputState.consume(report) {
                switch inputDispatch.dispatch(event, streaming: streaming) {
                case .host(let event): yieldLocked(observation(event, binding))
                case .plugin(let event): pluginInput(event)
                case nil: break
                }
            }
        }
    }

    /// The display mode switches between streaming and other modes. The input destination changed, and the old state is no longer continuous: both sides are rebuilt from scratch,
    /// to avoid re-sending releases or scrolls that went unreported during streaming after leaving streaming; on entering streaming the plugin is also notified separately to void.
    func displayModeChanged(
        enteringStreaming: Bool,
        binding: CDCSessionBinding,
        pluginInput: (DevicePluginDisplayInputEvent) -> Void
    ) {
        lock.withLock {
            inputState = CDCInputState()
            let change = inputDispatch.displayModeChanged(enteringStreaming: enteringStreaming)
            if let pluginEvent = change.plugin { pluginInput(pluginEvent) }
            yieldLocked(observation(change.host, binding))
        }
    }

    func publish(_ event: ScreenInboundEvent, binding: CDCSessionBinding) {
        lock.withLock {
            yieldLocked(observation(event, binding))
        }
    }

    /// Publish a user action. The device sends it only once with no ACK, and the same one passes only once within a connection generation; a duplicate returns false.
    @discardableResult
    func publishUserAction(_ action: ScreenSemanticInteractionAction, binding: CDCSessionBinding) -> Bool {
        lock.withLock {
            let key = UserActionKey(action)
            guard !seenUserActions.contains(key) else { return false }
            seenUserActions.insert(key)
            userActionOrder.append(key)
            if userActionOrder.count > Self.userActionHistoryLimit {
                seenUserActions.remove(userActionOrder.removeFirst())
            }
            yieldLocked(observation(.semanticInteraction(action), binding))
            return true
        }
    }

    /// Connection generation change: the device's input state, plugin input event number and generation, and user action records are rebuilt from scratch.
    func reset() {
        lock.withLock {
            inputState = CDCInputState()
            inputDispatch = DeviceInputDispatch()
            seenUserActions.removeAll()
            userActionOrder.removeAll()
        }
    }

    private func yieldLocked(_ observation: ScreenInboundObservation) {
        fanout.publishLocked(observation)
    }

    private func observation(
        _ event: ScreenInboundEvent,
        _ binding: CDCSessionBinding
    ) -> ScreenInboundObservation {
        ScreenInboundObservation(
            event: event,
            bindingGeneration: EndpointBindingGeneration(rawValue: binding.generation))
    }
}
