import AppKit
import Carbon.HIToolbox
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public final class GlobalShortcutToggleSource: PhysicalControlEventSource, @unchecked Sendable {
    public let events: AsyncStream<PhysicalControlEvent>

    private let continuation: AsyncStream<PhysicalControlEvent>.Continuation
    private let stateQueue = DispatchQueue(label: "com.startup.speechbar.global-shortcut")

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var isRecordingActive = false

    private static let hotKeySignature: OSType = 0x53505348 // "SPSH"
    private static let hotKeyIdentifier: UInt32 = 1

    public init() {
        var capturedContinuation: AsyncStream<PhysicalControlEvent>.Continuation?
        self.events = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation!
    }

    /// Register the global hotkey. init stays side-effect free, and this is called only when startup gate activation occurs.
    public func activate() {
        DispatchQueue.main.async { [weak self] in
            self?.registerHotKeyIfNeeded()
        }
    }

    /// Unregister the global hotkey (sign-out / gate deactivation). Keeping the event handler is harmless: with no registered hotkey there will be no events.
    public func deactivate() {
        guard let hotKeyRef else { return }
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }

        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    private func registerHotKeyIfNeeded() {
        // The event handler needs installing only once, but hotkey registration must be rebuilt on every activate:
        // deactivate only unregisters the hotkey, and if this is short-circuited by the handler, the hotkey never comes back after reactivation.
        if eventHandlerRef == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )

            let installStatus = InstallEventHandler(
                GetApplicationEventTarget(),
                Self.hotKeyHandler,
                1,
                &eventType,
                Unmanaged.passUnretained(self).toOpaque(),
                &eventHandlerRef
            )

            guard installStatus == noErr else {
                SlashVibeLog.log("failed to install global shortcut handler status=\(installStatus)", category: .hardware, level: .error)
                return
            }
        }

        registerHotKey()
    }

    private func registerHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }

        let hotKeyID = EventHotKeyID(
            signature: Self.hotKeySignature,
            id: Self.hotKeyIdentifier
        )

        let registerStatus = RegisterEventHotKey(
            RecordingShortcut.keyCode,
            RecordingShortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        guard registerStatus == noErr else {
            SlashVibeLog.log("failed to register global shortcut status=\(registerStatus)", category: .hardware, level: .error)
            return
        }

        SlashVibeLog.log("global shortcut registered shortcut=\(RecordingShortcut.displayString)", category: .hardware)
    }

    private static let hotKeyHandler: EventHandlerUPP = { _, eventRef, userData in
        guard let userData, let eventRef else {
            return noErr
        }

        let source = Unmanaged<GlobalShortcutToggleSource>
            .fromOpaque(userData)
            .takeUnretainedValue()

        return source.handleHotKeyEvent(eventRef)
    }

    private func handleHotKeyEvent(_ eventRef: EventRef) -> OSStatus {
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            eventRef,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )

        guard status == noErr else {
            return status
        }

        // Not our hot key: tell Carbon the event is unhandled so it continues
        // propagating to the next handler on GetApplicationEventTarget().
        // Returning noErr here would swallow other shortcuts registered on the
        // same application event target.
        guard hotKeyID.signature == Self.hotKeySignature, hotKeyID.id == Self.hotKeyIdentifier else {
            return OSStatus(eventNotHandledErr)
        }

        stateQueue.sync {
            isRecordingActive.toggle()
            SlashVibeLog.log("global shortcut triggered \(isRecordingActive ? "start" : "stop")", category: .hardware)
            continuation.yield(
                PhysicalControlEvent(
                    source: .globalShortcut,
                    kind: isRecordingActive ? .pushToTalkPressed : .pushToTalkReleased
                )
            )
        }

        return noErr
    }
}
