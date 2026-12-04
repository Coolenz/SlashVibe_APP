@preconcurrency import ApplicationServices
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public final class GlobalRotaryKeyTestSource: PhysicalControlEventSource, @unchecked Sendable {
    public let events: AsyncStream<PhysicalControlEvent>

    private let continuation: AsyncStream<PhysicalControlEvent>.Continuation
    private let stateQueue = DispatchQueue(label: "com.startup.speechbar.rotary-test")
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let installRetry = CGEventTapInstallRetry()
    private var lastEmissionAt: Date?

    private static let leftArrowKeyCode: CGKeyCode = 123
    private static let rightArrowKeyCode: CGKeyCode = 124
    private static let jKeyCode: CGKeyCode = 38
    private static let kKeyCode: CGKeyCode = 40
    private static let minimumEventSpacing: TimeInterval = 0.22

    public init() {
        var capturedContinuation: AsyncStream<PhysicalControlEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation!
    }

    /// Install the event tap. init stays side-effect free, and this is called only when startup gate activation occurs; when Accessibility permission has not been obtained it retries every 2s.
    public func activate() {
        installEventTapIfPossible()
        rotaryDebugLog("installed keyboard rotary test source: Ctrl+Option+J/K (preferred), Ctrl+Option+Left/Right (compat)")
    }

    /// Remove the event tap and stop retrying (sign-out / gate deactivation).
    public func deactivate() {
        cancelInstallRetry()

        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }

        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }

        stateQueue.sync {
            lastEmissionAt = nil
        }
    }

    deinit {
        installRetry.cancel()

        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }

        if let eventTap {
            CFMachPortInvalidate(eventTap)
        }
    }

    private func installEventTapIfPossible() {
        guard eventTap == nil else {
            cancelInstallRetry()
            return
        }

        guard AXIsProcessTrusted() else {
            scheduleInstallRetry()
            return
        }

        let mask = 1 << CGEventType.keyDown.rawValue

        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: Self.eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            SlashVibeLog.log("failed to create rotary-test event tap", category: .hardware, level: .error)
            scheduleInstallRetry()
            return
        }

        self.eventTap = eventTap

        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        self.runLoopSource = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)
        cancelInstallRetry()
    }

    private func scheduleInstallRetry() {
        installRetry.schedule { [weak self] in self?.installEventTapIfPossible() }
    }

    private func cancelInstallRetry() {
        installRetry.cancel()
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }

        let source = Unmanaged<GlobalRotaryKeyTestSource>
            .fromOpaque(userInfo)
            .takeUnretainedValue()

        return source.handleEventTap(type: type, event: event)
    }

    private func handleEventTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            rotaryDebugLog("ignored keyboard autorepeat")
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags.intersection([
            .maskControl,
            .maskAlternate,
            .maskCommand,
            .maskShift,
            .maskSecondaryFn
        ])

        guard flags.contains(.maskControl), flags.contains(.maskAlternate) else {
            return Unmanaged.passUnretained(event)
        }

        let disallowedFlags = flags.intersection([
            .maskCommand,
            .maskShift,
            .maskSecondaryFn
        ])
        guard disallowedFlags.isEmpty else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let kind: PhysicalControlEventKind

        switch keyCode {
        case Self.leftArrowKeyCode, Self.jKeyCode:
            kind = .rotaryCounterClockwise
        case Self.rightArrowKeyCode, Self.kKeyCode:
            kind = .rotaryClockwise
        default:
            return Unmanaged.passUnretained(event)
        }

        rotaryDebugLog(
            "keyboard rotary event captured: keyCode=\(keyCode), flags=\(event.flags.rawValue), direction=\(kind == .rotaryClockwise ? "next" : "previous")"
        )

        let shouldEmit = stateQueue.sync { () -> Bool in
            let now = Date()
            if let lastEmissionAt,
               now.timeIntervalSince(lastEmissionAt) < Self.minimumEventSpacing {
                return false
            }
            self.lastEmissionAt = now
            return true
        }

        guard shouldEmit else {
            rotaryDebugLog("ignored rotary event because it arrived within debounce window")
            return Unmanaged.passUnretained(event)
        }

        continuation.yield(
            PhysicalControlEvent(
                source: .keyboardRotaryTest,
                kind: kind
            )
        )

        return Unmanaged.passUnretained(event)
    }
}
