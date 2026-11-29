import AppKit
import Foundation
import SlashVibeDeviceProtocols
import os
import SlashVibeDomain

private func debugLog(_ message: String) {
    SlashVibeLog.log(message, category: .voice)
}

public enum FocusedTextTranscriptPublisherError: LocalizedError {
    case accessibilityPermissionRequired
    case noFocusedInputTarget
    case insertionFailed

    public var errorDescription: String? {
        switch self {
        case .accessibilityPermissionRequired:
            return "Transcript ready, but SlashVibe still lacks Accessibility access. Enable it in System Settings, then fully quit and reopen the app once."
        case .noFocusedInputTarget:
            return "Transcript ready, but no editable text field is focused."
        case .insertionFailed:
            return "Transcript ready, but insertion into the focused app failed."
        }
    }
}

public final class FocusedTextTranscriptPublisher: TranscriptPublishPort, @unchecked Sendable {
    fileprivate static let pasteKeyCode: CGKeyCode = 9
    fileprivate static let syntheticMarker: Int64 = 0x53504253
    private static let duplicateSuppressionWindow: TimeInterval = 1.0
    private static let activationSettlingDelay: Duration = .milliseconds(80)
    private static let restoredFocusSettlingDelay: Duration = .milliseconds(40)
    /// Minimum stable wait after Cmd+V is sent and before AX landing confirmation starts; it is not a consumption receipt.
    /// Without an AX probe this fixed delay must not be taken as consumed; the transcription must stay on the clipboard.
    private static let pasteConsumptionDelay: Duration = .milliseconds(60)
    /// Upper limit for paste landing confirmation: if the target App reads the clipboard later than this window (e.g. a busy Electron app), recovery is abandoned and
    /// the transcription is kept. The old content is restored only after consumption is confirmed within the window, so the target App does not paste the old clipboard.
    private static let pasteConsumptionConfirmationWindow: Duration = .milliseconds(800)
    private static let pasteConsumptionPollInterval: Duration = .milliseconds(40)
    /// nspasteboard.org transient convention (http://nspasteboard.org): writes carrying this marker should not be recorded by
    /// clipboard history tools (observed: macOS 26 focused clipboard history honors it). Both the transcription write and the restore write after paste
    /// carry it: the transcription stays out of history, and the restore is not treated as a new copy (old content timestamp/order unchanged).
    /// The target App's paste reads the string type and is unaffected by the extra marker.
    static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private let clipboardWriter: (@MainActor @Sendable (String) -> Bool)?
    private let applicationTracker: FrontmostApplicationTracker
    /// Test-only seam: when set, replaces the real external paste path. Production leaves this nil.
    private let externalDelivery: (@Sendable (String) async -> TranscriptDeliveryOutcome)?
    /// Test-only seam: when non-nil, replaces `AccessibilityPermissionManager.isTrusted()`.
    private let accessibilityTrustOverride: Bool?
    /// Test-only seam: when set, replaces `pasteIntoFocusedApplication` after the
    /// clipboard is prepared. Production leaves this nil.
    private let pastePerformer: (@Sendable (_ text: String, _ processIdentifier: pid_t?) async -> Bool)?
    /// Test-only seam: when non-nil, replaces AX paste-consumption confirmation.
    private let pasteConsumptionConfirmationOverride: Bool?
    /// Whether the transcription stays on the clipboard after a successful paste (and enters clipboard history). Default false: after confirmed paste consumption the
    /// original clipboard is restored; when it cannot be confirmed the transcription is still kept, prioritizing correct delivery. The composition root injects the settings read.
    private let keepsTranscriptInClipboardHistory: @Sendable () -> Bool
    /// True during guided trial speaking (voice preview): does not write the clipboard, activate the target App or send Cmd+V,
    /// the transcription goes only into local history (inline preview on the guide card).
    private let deliverySuppressed = OSAllocatedUnfairLock<Bool>(initialState: false)
    private var rememberedTarget: CapturedFocusTarget?
    private var rememberedSourceApplication: CapturedSourceApplication?
    private var lastSuccessfulPublish: SuccessfulPublish?
    /// pids for which Electron AX activation was already requested (activation is kept and not restored; dedup avoids setting it again on every dictation).
    private var axActivationRequestedPids: Set<pid_t> = []

    public init(
        applicationTracker: FrontmostApplicationTracker,
        externalDelivery: (@Sendable (String) async -> TranscriptDeliveryOutcome)? = nil,
        accessibilityTrustOverride: Bool? = nil,
        pastePerformer: (@Sendable (_ text: String, _ processIdentifier: pid_t?) async -> Bool)? = nil,
        pasteConsumptionConfirmationOverride: Bool? = nil,
        keepsTranscriptInClipboardHistory: @escaping @Sendable () -> Bool = { false },
        clipboardWriter: (@MainActor @Sendable (String) -> Bool)? = nil
    ) {
        self.clipboardWriter = clipboardWriter
        self.applicationTracker = applicationTracker
        self.externalDelivery = externalDelivery
        self.accessibilityTrustOverride = accessibilityTrustOverride
        self.pastePerformer = pastePerformer
        self.pasteConsumptionConfirmationOverride = pasteConsumptionConfirmationOverride
        self.keepsTranscriptInClipboardHistory = keepsTranscriptInClipboardHistory
    }

    /// Suppresses real delivery during trial speaking (called by RuntimeActivationGate on lazy activation / wrap-up).
    public func setDeliverySuppressed(_ suppressed: Bool) {
        deliverySuppressed.withLock { $0 = suppressed }
    }

    private func isDeliverySuppressed() -> Bool {
        deliverySuppressed.withLock { $0 }
    }

    public func captureCurrentTarget() async {
        _ = AccessibilityPermissionManager.requestTrustForTextDelivery()
        await MainActor.run {
            let externalApplication = currentFrontmostExternalApplication()
            let target = captureFocusTarget()
            rememberedTarget = target
            let application = target.flatMap { applicationTracker.application(processIdentifier: $0.processIdentifier) } ?? externalApplication
            rememberedSourceApplication = application.map {
                CapturedSourceApplication(
                    processIdentifier: $0.processIdentifier,
                    identity: AppIdentity(bundleId: $0.bundleIdentifier ?? "", displayName: $0.localizedName),
                    window: target?.windowElement
                )
            } ?? CapturedSourceApplication(processIdentifier: 0, identity: AppIdentity(bundleId: ""), window: nil)
        }
    }

    public func clearCapturedTarget() async {
        await MainActor.run {
            rememberedTarget = nil
            rememberedSourceApplication = nil
        }
    }

    public func publish(_ text: String) async -> TranscriptDeliveryOutcome {
        if isDeliverySuppressed() {
            // No real delivery during trial speaking. Returns nominal .pasted: the history coordinator does not consume the outcome,
            // the toast is not visible during the guide phase; this only skips activating the external App / clipboard write / Cmd+V.
            debugLog("delivery suppressed (voice preview), chars=\(text.count)")
            return .pasted
        }

        if let externalDelivery {
            return await externalDelivery(text)
        }

        if accessibilityTrustOverride == nil {
            _ = AccessibilityPermissionManager.requestTrustForTextDelivery()
        }
        let isTrusted = accessibilityTrustOverride ?? AccessibilityPermissionManager.isTrusted()
        debugLog("publish started, trusted=\(isTrusted), chars=\(text.count)")

        let capturedTarget = await MainActor.run {
            rememberedTarget ?? captureFocusTarget()
        }
        let fallbackProcessIdentifier = await MainActor.run {
            currentExternalProcessIdentifier()
        }
        let targetProcessIdentifier = capturedTarget?.processIdentifier ?? fallbackProcessIdentifier
        let hasVerifiedTargetElement = capturedTarget?.element != nil
        let duplicateOutcome = await MainActor.run { () -> TranscriptDeliveryOutcome? in
            guard hasVerifiedTargetElement,
                isDuplicatePublish(
                    text: text,
                    processIdentifier: targetProcessIdentifier
                ) else { return nil }
            return lastSuccessfulPublish?.outcome
        }
        if let duplicateOutcome {
            debugLog(
                "suppressed duplicate publish pid=\(targetProcessIdentifier ?? 0), chars=\(text.count)"
            )
            return duplicateOutcome
        }

        // The default policy snapshots the old clipboard first, but restores it only after confirming the target App has consumed the transcription.
        // The clipboard fallback without AX permission and any paste that cannot be confirmed must keep the transcription.
        let clipboardRestore = await MainActor.run { () -> ClipboardRestoreSnapshot? in
            guard isTrusted, !keepsTranscriptInClipboardHistory() else { return nil }
            return ClipboardRestoreSnapshot(current: NSPasteboard.general)
        }

        // Paste landing probe: records the AX value of the focused input field before the paste and the transcription text,
        // then after the paste uses them to confirm consumption (read success + value change + new value contains the transcription) before restoring the clipboard.
        let pasteConsumptionProbe = await MainActor.run { () -> PasteConsumptionProbe? in
            guard let element = capturedTarget?.element else { return nil }
            return PasteConsumptionProbe(
                element: element,
                valueBeforePaste: stringValue(for: element),
                transcript: text
            )
        }

        // Single-write contract: put text on the clipboard first, then attempt
        // at most one Cmd+V. Never AX-write the field as a second strategy.
        //
        // The transient marker must precede the text landing on the pasteboard, and no call that might yield (such as a settings
        // read) may be inserted between the two steps: event-based listeners (macOS 26 focused clipboard history) sample immediately
        // on changeCount change, and catching the moment of "content present, no marker" records the transcription into history (observed).
        let marksTranscriptTransient = !keepsTranscriptInClipboardHistory()
        let copied = await MainActor.run {
            if let clipboardWriter { return clipboardWriter(text) }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if marksTranscriptTransient {
                pasteboard.setData(Data(), forType: Self.transientPasteboardType)
            }
            return pasteboard.setString(text, forType: .string)
        }
        guard copied else { return .clipboardWriteFailed }

        guard isTrusted else {
            return .copiedToClipboard
        }

        // Focus gate: skip activation and window restoration when the target App is already in the foreground. The recording overlay is
        // non-activating, so in the normal flow focus never leaves the target; activation/restoration runs only when focus has drifted
        // (user switched away / target pid unknown), avoiding needless foreground/background switching.
        let targetNeedsActivation = await MainActor.run { () -> Bool in
            guard let targetProcessIdentifier else { return true }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier != targetProcessIdentifier
        }

        if pastePerformer == nil, targetNeedsActivation {
            let activated = await MainActor.run {
                if let targetProcessIdentifier {
                    return applicationTracker.activate(processIdentifier: targetProcessIdentifier)
                }
                return applicationTracker.activateLastExternalApplication()
            }
            if activated {
                await waitForTargetApplicationToBecomeFrontmost(processIdentifier: targetProcessIdentifier)
            }
        }

        let pasted: Bool
        if let pastePerformer {
            pasted = await pastePerformer(text, targetProcessIdentifier)
        } else {
            pasted = await pasteIntoFocusedApplication(
                text,
                preferredTarget: capturedTarget,
                restoresFocus: targetNeedsActivation
            )
        }

        if pasted {
            // Landing confirmation only decides whether to restore the old clipboard, not the delivery result: targets such as browser web inputs, Electron,
            // and terminals cannot expose an AX value, so confirmation necessarily fails, but Cmd+V has been delivered. When unconfirmed the transcription stays on the clipboard.
            let consumptionConfirmed = await waitForPasteConsumption(probe: pasteConsumptionProbe)
            let outcome: TranscriptDeliveryOutcome = .pasted
            await MainActor.run {
                recordSuccessfulPublish(
                    text: text,
                    processIdentifier: targetProcessIdentifier,
                    outcome: outcome
                )
            }
            if consumptionConfirmed, let clipboardRestore {
                // Restore after paste landing is confirmed: when a slow App reads the clipboard later than the fixed delay,
                // restoring too early would paste the old content and lose the transcription.
                await MainActor.run {
                    clipboardRestore.restore(into: NSPasteboard.general)
                }
            }
            if !consumptionConfirmed {
                debugLog("paste unconfirmed; transcript left on clipboard, clipboard not restored")
            }
            return outcome
        }

        debugLog("paste shortcut was not posted; leaving transcript on clipboard")
        return .copiedToClipboard
    }

    @MainActor
    private func pasteIntoFocusedApplication(
        _ text: String,
        preferredTarget: CapturedFocusTarget?,
        restoresFocus: Bool
    ) async -> Bool {
        // Do not rewrite the clipboard here: publish already wrote the transcription with the transient marker, and writing again would overwrite
        // the marker, and an unmarked transcription would be sampled and recorded by clipboard history tools (observed on macOS 26).
        await waitForModifierKeysToBeReleased()

        if restoresFocus {
            // Give the target app a moment to fully activate and accept input.
            try? await Task.sleep(for: Self.activationSettlingDelay)

            if let preferredTarget {
                let restored = restoreFocus(to: preferredTarget)
                debugLog("restoreFocus result = \(restored), pid = \(preferredTarget.processIdentifier)")
                if restored {
                    try? await Task.sleep(for: Self.restoredFocusSettlingDelay)
                }
            }
        }

        // Single channel: session-wide HID Cmd+V (open-typeless-aligned).
        // Focus capture above already activated/restored the target app.
        let pasted = postPasteShortcut()
        debugLog("session-wide CGEvent paste shortcut posted, result = \(pasted)")

        if pasted {
            // Minimum stable wait; it is not consumption confirmation, and clipboard restoration has a separate AX gate (see publish).
            try? await Task.sleep(for: Self.pasteConsumptionDelay)
        }

        return pasted
    }

    @MainActor
    private func isDuplicatePublish(text: String, processIdentifier: pid_t?) -> Bool {
        guard let lastSuccessfulPublish else { return false }
        guard lastSuccessfulPublish.text == text else { return false }
        guard lastSuccessfulPublish.processIdentifier == processIdentifier else { return false }

        return Date().timeIntervalSince(lastSuccessfulPublish.occurredAt) <= Self.duplicateSuppressionWindow
    }

    @MainActor
    private func recordSuccessfulPublish(text: String, processIdentifier: pid_t?, outcome: TranscriptDeliveryOutcome) {
        lastSuccessfulPublish = SuccessfulPublish(
            text: text,
            processIdentifier: processIdentifier,
            occurredAt: Date(),
            outcome: outcome
        )
    }

    @MainActor
    private func captureFocusTarget() -> CapturedFocusTarget? {
        if let target = systemWideCaptureFocusTarget() {
            return target
        }

        guard let processIdentifier = currentExternalProcessIdentifier() else {
            debugLog("captureFocusTarget: no last external pid")
            return nil
        }

        let target = captureFocusTarget(processIdentifier: processIdentifier)
        if target?.element == nil {
            requestElectronAXActivation(processIdentifier: processIdentifier)
        }
        return target
    }

    /// Electron/Chromium lazy activation patch: when the focused element cannot be obtained, sets
    /// AXEnhancedUserInterface=true on the target app to force-activate the renderer AX tree (observed to be fully readable after about 3s).
    /// It is kept after setting and not restored: this dictation's context is missing (the tree is not yet active), but the tree stays active,
    /// so later dictations in that app can read AX content immediately.
    @MainActor
    private func requestElectronAXActivation(processIdentifier: pid_t) {
        guard AccessibilityPermissionManager.isTrusted() else { return }
        guard !axActivationRequestedPids.contains(processIdentifier) else { return }
        axActivationRequestedPids.insert(processIdentifier)

        let status = AccessibilityPermissionManager.setEnhancedUserInterface(processIdentifier: processIdentifier)
        debugLog("electron AX activation requested pid=\(processIdentifier) status=\(status.rawValue)")
    }

    @MainActor
    private func systemWideCaptureFocusTarget() -> CapturedFocusTarget? {
        guard AccessibilityPermissionManager.isTrusted() else {
            debugLog("captureFocusTarget(system): accessibility not trusted")
            return nil
        }

        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )

        guard focusedStatus == .success, let focusedValue else {
            debugLog("captureFocusTarget(system): focused element status = \(focusedStatus.rawValue)")
            return nil
        }

        let focusedElement = focusedValue as! AXUIElement
        var processIdentifier: pid_t = 0
        let pidStatus = AXUIElementGetPid(focusedElement, &processIdentifier)
        guard pidStatus == .success, processIdentifier != 0 else {
            debugLog("captureFocusTarget(system): pid status = \(pidStatus.rawValue)")
            return nil
        }

        if applicationTracker.application(processIdentifier: processIdentifier)?.bundleIdentifier == Bundle.main.bundleIdentifier {
            // Own app focus: the app itself is not a dictation delivery target, ignore it and fall back to the previous external app.
            debugLog(
                "captureFocusTarget(system): focused element belongs to self app, ignoring role=\(stringAttribute(kAXRoleAttribute as CFString, from: focusedElement) ?? "nil")"
            )
            return nil
        }

        if let frontmost = currentFrontmostExternalApplication(),
           frontmost.processIdentifier != processIdentifier {
            debugLog(
                "captureFocusTarget(system): stale focused pid=\(processIdentifier), frontmost pid=\(frontmost.processIdentifier)"
            )
            return captureFocusTarget(processIdentifier: frontmost.processIdentifier)
        }

        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        let windowElement = windowElement(for: focusedElement)
        let editableElement = isEditableInput(focusedElement) ? focusedElement : nil
        let bundleIdentifier = applicationTracker.application(processIdentifier: processIdentifier)?.bundleIdentifier ?? "unknown"
        let frozenWindow = FocusedWindowBinder.bind(windowElement: windowElement, processIdentifier: processIdentifier)
        if windowElement != nil, frozenWindow == nil {
            // Contract: an exact-binding failure logs a failure reason, and this session explicitly has no visual context (no guessing fallback).
            debugLog("window freeze binding failed pid=\(processIdentifier)")
        }
        let capturedTarget = CapturedFocusTarget(
            processIdentifier: processIdentifier,
            applicationElement: applicationElement,
            windowElement: windowElement,
            frozenWindow: frozenWindow,
            rawFocusedElement: focusedElement,
            element: editableElement
        )
        debugLog(
            "captureFocusTarget(system): pid=\(processIdentifier), bundle=\(bundleIdentifier), hasElement=\(editableElement != nil), hasWindow=\(windowElement != nil), frozenWindowID=\(frozenWindow.map { String($0.windowID) } ?? "nil")"
        )
        return capturedTarget
    }

    @MainActor
    private func captureFocusTarget(processIdentifier: pid_t) -> CapturedFocusTarget? {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        let focusedElement = focusedElement(processIdentifier: processIdentifier)
        let editableElement = focusedElement.flatMap { isEditableInput($0) ? $0 : nil }
        let windowElement =
            editableElement.flatMap(windowElement(for:))
            ?? focusedWindowElement(for: applicationElement)
        let bundleIdentifier = applicationTracker.application(processIdentifier: processIdentifier)?.bundleIdentifier ?? "unknown"
        let frozenWindow = FocusedWindowBinder.bind(windowElement: windowElement, processIdentifier: processIdentifier)
        if windowElement != nil, frozenWindow == nil {
            debugLog("window freeze binding failed pid=\(processIdentifier)")
        }
        let capturedTarget = CapturedFocusTarget(
            processIdentifier: processIdentifier,
            applicationElement: applicationElement,
            windowElement: windowElement,
            frozenWindow: frozenWindow,
            rawFocusedElement: focusedElement,
            element: editableElement
        )
        debugLog(
            "captureFocusTarget(app): pid=\(processIdentifier), bundle=\(bundleIdentifier), hasElement=\(editableElement != nil), hasWindow=\(windowElement != nil), frozenWindowID=\(frozenWindow.map { String($0.windowID) } ?? "nil")"
        )
        return capturedTarget
    }

    @MainActor
    private func focusedElement(processIdentifier: pid_t) -> AXUIElement? {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        var focusedValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            applicationElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )

        guard status == .success else { return nil }
        return (focusedValue as! AXUIElement)
    }

    @MainActor
    private func currentExternalProcessIdentifier() -> pid_t? {
        currentFrontmostExternalApplication()?.processIdentifier
            ?? applicationTracker.lastExternalProcessIdentifier()
    }

    @MainActor
    private func currentFrontmostExternalApplication() -> NSRunningApplication? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else {
            return nil
        }
        guard frontmost.bundleIdentifier != Bundle.main.bundleIdentifier else {
            return nil
        }
        return frontmost
    }

    @MainActor
    private func stringValue(for element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            element,
            kAXValueAttribute as CFString,
            &value
        )

        guard status == .success else { return nil }
        return value as? String
    }

    @MainActor
    private func restoreFocus(to target: CapturedFocusTarget) -> Bool {
        var restored = false

        if applicationTracker.activate(processIdentifier: target.processIdentifier) {
            restored = true
        }

        let frontmostStatus = AXUIElementSetAttributeValue(
            target.applicationElement,
            kAXFrontmostAttribute as CFString,
            kCFBooleanTrue
        )
        if frontmostStatus == .success {
            restored = true
        }

        // Raise the captured window only — do not AXPress or force-focus the
        // element (Electron composers often lose the text field when poked).
        if let windowElement = target.windowElement {
            let raiseStatus = AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString)
            if raiseStatus == .success {
                restored = true
            }

            let mainStatus = AXUIElementSetAttributeValue(
                windowElement,
                kAXMainAttribute as CFString,
                kCFBooleanTrue
            )
            if mainStatus == .success {
                restored = true
            }
        }

        return restored
    }

    @MainActor
    private func windowElement(for element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            element,
            kAXWindowAttribute as CFString,
            &value
        )

        guard status == .success, let value else { return nil }
        return (value as! AXUIElement)
    }

    @MainActor
    private func focusedWindowElement(for applicationElement: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            applicationElement,
            kAXFocusedWindowAttribute as CFString,
            &value
        )

        guard status == .success, let value else { return nil }
        return (value as! AXUIElement)
    }

    @MainActor
    private func postPasteShortcut() -> Bool {
        guard AccessibilityPermissionManager.isTrusted() else {
            debugLog("session-wide CGEvent paste skipped because accessibility is not trusted")
            return false
        }

        guard let source = CGEventSource(stateID: .combinedSessionState) ?? CGEventSource(stateID: .hidSystemState) else {
            return false
        }

        // Post only once. Posting to multiple taps can make some apps consume
        // the same Cmd+V more than once, which is why duplicate / triplicate
        // pastes were happening.
        return postPasteShortcutOnTap(with: source, tap: .cghidEventTap)
    }

    private func waitForTargetApplicationToBecomeFrontmost(processIdentifier: pid_t?) async {
        guard let processIdentifier else {
            try? await Task.sleep(for: .milliseconds(300))
            return
        }

        for _ in 0..<10 {
            let isFrontmost = await MainActor.run {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier
            }
            if isFrontmost {
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Paste landing confirmation: for the confirmation conditions see `isPasteConsumed(before:current:transcript:)`.
    /// Both no probe and still unconfirmed at the limit return false; the caller must keep the transcription and must not guess completion of consumption with a fixed delay.
    private func waitForPasteConsumption(probe: PasteConsumptionProbe?) async -> Bool {
        if let pasteConsumptionConfirmationOverride {
            return pasteConsumptionConfirmationOverride
        }
        guard let probe else {
            debugLog("paste consumption unconfirmed: AX probe unavailable")
            return false
        }
        let deadline = ContinuousClock.now + Self.pasteConsumptionConfirmationWindow
        while ContinuousClock.now < deadline {
            let consumed = await MainActor.run {
                Self.isPasteConsumed(
                    before: probe.valueBeforePaste,
                    current: stringValue(for: probe.element),
                    transcript: probe.transcript
                )
            }
            if consumed {
                debugLog("paste consumption confirmed via AX value change containing transcript")
                return true
            }
            try? await Task.sleep(for: Self.pasteConsumptionPollInterval)
        }
        debugLog("paste consumption unconfirmed within grace window")
        return false
    }

    /// Paste consumption judgment: confirmed only when "baseline and new value are both read successfully + value changed + new value contains the full transcription".
    /// Any read failure (nil) counts as unconfirmed: a transient AX failure on a busy target (such as Electron) must not be
    /// treated as a value change, otherwise the old content would be restored before the target reads the clipboard, pasting the old text.
    /// A change whose new value does not contain the transcription (dashboard streaming refresh, React re-render swapping nodes and other unrelated changes) likewise does not count as consumption;
    /// when the target rewrites the pasted text (smart quote normalization, etc.) and the containment check fails, it is treated as unconfirmed, which only means no restore,
    /// and delivery is unaffected.
    static func isPasteConsumed(before: String?, current: String?, transcript: String) -> Bool {
        guard let before, let current, current != before else { return false }
        return current.contains(transcript)
    }

    @MainActor
    private func waitForModifierKeysToBeReleased() async {
        for _ in 0..<75 {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            let blockingFlags: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
            if !flags.intersection(blockingFlags).isEmpty {
                try? await Task.sleep(for: .milliseconds(40))
                continue
            }
            debugLog("modifier keys released before paste")
            return
        }
        debugLog("modifier keys still active when paste timeout elapsed")
    }

    @MainActor
    private func isEditableInput(_ element: AXUIElement) -> Bool {
        if boolAttribute(kAXEnabledAttribute as CFString, from: element) == false {
            return false
        }

        let role = stringAttribute(kAXRoleAttribute as CFString, from: element) ?? ""
        let subrole = stringAttribute(kAXSubroleAttribute as CFString, from: element) ?? ""
        let editable = boolAttribute("AXEditable" as CFString, from: element) ?? false

        if editable {
            return true
        }

        let acceptedRoles: Set<String> = [
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            "AXSearchField",
            kAXComboBoxRole as String
        ]

        if acceptedRoles.contains(role) {
            return true
        }

        if role == kAXGroupRole as String && subrole.lowercased().contains("text") {
            return true
        }

        return false
    }

    @MainActor
    private func stringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success else { return nil }
        return value as? String
    }

    @MainActor
    private func boolAttribute(_ attribute: CFString, from element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success else { return nil }

        if let value = value as? Bool {
            return value
        }
        if let value = value as? NSNumber {
            return value.boolValue
        }
        return nil
    }

}

extension FocusedTextTranscriptPublisher: TranscriptTargetCapturePort, FrozenWindowSource, CapturedFocusedElementSource {
    /// key-down frozen window (for visual capture). Binding completes at the same linearization point as `captureCurrentTarget`;
    /// nil when binding fails (this session has no visual context, no fallback guessing).
    @MainActor
    public func frozenWindow() async -> FrozenWindow? {
        rememberedTarget?.frozenWindow
    }

    /// Composer identity anchor for AI scene AX capture: the key-down focused element. Prefers an editable element
    /// (inside the input field), and falls back to the raw focused element when classification fails (still in the input area, enough for composer judgment).
    /// Passed out wrapped in CapturedFocusedElement: its single usage domain is AXCaptureActor.
    @MainActor
    public func capturedSourceApplication() async -> CapturedSourceApplication? {
        rememberedSourceApplication
    }

    @MainActor
    public func capturedFocusedElement() async -> CapturedFocusedElement? {
        guard let element = rememberedTarget?.element ?? rememberedTarget?.rawFocusedElement else {
            return nil
        }
        return CapturedFocusedElement(element: element)
    }
}

private final class CapturedFocusTarget: @unchecked Sendable {
    let processIdentifier: pid_t
    let applicationElement: AXUIElement
    let windowElement: AXUIElement?
    /// Target window frozen at key-down (AX focused window → exact CGWindowID binding); nil when binding fails.
    let frozenWindow: FrozenWindow?
    /// Raw reference of the system focused element (without asking whether it is editable) -- fallback for the tail capture anchor:
    /// when contenteditable classification fails `element` is nil, but the raw focus is still the correct anchor for the input area.
    let rawFocusedElement: AXUIElement?
    let element: AXUIElement?

    init(
        processIdentifier: pid_t,
        applicationElement: AXUIElement,
        windowElement: AXUIElement?,
        frozenWindow: FrozenWindow?,
        rawFocusedElement: AXUIElement?,
        element: AXUIElement?
    ) {
        self.processIdentifier = processIdentifier
        self.applicationElement = applicationElement
        self.windowElement = windowElement
        self.frozenWindow = frozenWindow
        self.rawFocusedElement = rawFocusedElement
        self.element = element
    }
}

@MainActor
private struct SuccessfulPublish {
    let text: String
    let processIdentifier: pid_t?
    let occurredAt: Date
    let outcome: TranscriptDeliveryOutcome
}

/// Paste landing probe: target input field + AX value snapshot before the paste + transcription text.
/// AXUIElement is a CF type not marked Sendable; like CapturedFocusTarget it is handled with @unchecked.
private struct PasteConsumptionProbe: @unchecked Sendable {
    let element: AXUIElement
    let valueBeforePaste: String?
    let transcript: String
}

/// Clipboard snapshot before the paste: restored only after confirming the target has consumed the transcription, so the transcription does not remain as the current clipboard content.
/// Not restored when it cannot be confirmed, to avoid the target App reading the clipboard late and pasting the old content.
/// Captures data per type; types whose data cannot be captured are ignored.
@MainActor
private struct ClipboardRestoreSnapshot {
    private let items: [(type: NSPasteboard.PasteboardType, data: Data)]

    init(current: NSPasteboard) {
        let types = current.types ?? []
        var captured: [(NSPasteboard.PasteboardType, Data)] = []
        for type in types {
            if let data = current.data(forType: type) {
                captured.append((type, data))
            }
        }
        items = captured
    }

    func restore(into pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        if !items.isEmpty {
            // Marker first (same write-order contract as publish): prevents listeners from sampling the unmarked moment
            // after the restored content lands on the pasteboard but before the marker is added, and treating the restore as a new copy.
            pasteboard.setData(Data(), forType: FocusedTextTranscriptPublisher.transientPasteboardType)
        }
        for item in items {
            pasteboard.setData(item.data, forType: item.type)
        }
    }
}

@MainActor
private func postPasteShortcutOnTap(
    with source: CGEventSource,
    tap: CGEventTapLocation
) -> Bool {
    postShortcutOnTap(
        with: source,
        keyCode: FocusedTextTranscriptPublisher.pasteKeyCode,
        tap: tap
    )
}

@MainActor
private func postShortcutOnTap(
    with source: CGEventSource,
    keyCode: CGKeyCode,
    tap: CGEventTapLocation
) -> Bool {
    let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
    let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)

    guard let keyDown, let keyUp else {
        return false
    }

    keyDown.flags = CGEventFlags.maskCommand
    keyUp.flags = CGEventFlags.maskCommand
    keyDown.setIntegerValueField(CGEventField.eventSourceUserData, value: FocusedTextTranscriptPublisher.syntheticMarker)
    keyUp.setIntegerValueField(CGEventField.eventSourceUserData, value: FocusedTextTranscriptPublisher.syntheticMarker)
    keyDown.post(tap: tap)
    keyUp.post(tap: tap)
    return true
}
