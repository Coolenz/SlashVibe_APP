import AppKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
public final class CodexConversationScrollAdapter: HostConversationScrollPort {
    private var target: ConversationScrollTarget?
    private var anchor: JumpAnchor?
    private var delivering = false
    private var observation: (any ConversationScrollWindowSubscription)?
    private let resolveTarget: () throws -> ConversationScrollTarget
    private let observeWindow: (ConversationScrollTarget, @escaping @MainActor (ConversationScrollWindowChange) -> Void) throws -> any ConversationScrollWindowSubscription
    private let frontmostPID: () -> pid_t?
    private let sendPixels: (Int, CGPoint) throws -> Void
    private let isTrusted: () -> Bool

    public convenience init() {
        self.init(
            resolveTarget: { try ConversationScrollTargetResolver().resolve() },
            observeWindow: { try ConversationScrollWindowObserver(target: $0, onChange: $1) },
            frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            sendPixels: { pixels, point in
                guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                    wheel1: Int32(clamping: -pixels), wheel2: 0, wheel3: 0) else {
                    throw HostConversationScrollError.eventCreationFailed
                }
                event.location = point
                event.flags = []
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.post(tap: .cgSessionEventTap)
            },
            isTrusted: { AXIsProcessTrusted() }
        )
    }

    init(resolveTarget: @escaping () throws -> ConversationScrollTarget,
         observeWindow: @escaping (ConversationScrollTarget, @escaping @MainActor (ConversationScrollWindowChange) -> Void) throws -> any ConversationScrollWindowSubscription,
         frontmostPID: @escaping () -> pid_t?,
         sendPixels: @escaping (Int, CGPoint) throws -> Void,
         isTrusted: @escaping () -> Bool) {
        self.resolveTarget = resolveTarget
        self.observeWindow = observeWindow
        self.frontmostPID = frontmostPID
        self.sendPixels = sendPixels
        self.isTrusted = isTrusted
    }

    public func prepare(for anchor: JumpAnchor) throws(HostConversationScrollError) {
        guard case .application(.codexThread) = anchor else { resetTarget(); throw .unsupportedHost }
        if self.anchor == anchor, let target, frontmostPID() == target.pid {
            delivering = true
            return
        }
        resetTarget()
        guard isTrusted() else { throw .permissionMissing }
        do {
            try locate(for: anchor)
            delivering = true
        } catch { throw .targetUnavailable }
    }

    public func scroll(pixels: Int) throws(HostConversationScrollError) {
        guard pixels != 0 else { return }
        // No AX queries here: geometry is maintained by window notifications.
        guard delivering, let target, frontmostPID() == target.pid else {
            clearTarget()
            throw .targetChanged
        }
        do { try sendPixels(pixels, target.point) }
        catch { throw .eventCreationFailed }
    }

    /// Ending a gesture retains calibration and its window observation.
    public func clearTarget() { delivering = false }

    /// A return, new handoff or transport session drops calibration entirely.
    public func resetTarget() {
        delivering = false
        target = nil
        anchor = nil
        observation?.cancel()
        observation = nil
    }

    private func locate(for anchor: JumpAnchor) throws {
        let resolved = try resolveTarget()
        let observation = try observeWindow(resolved) { [weak self] change in
            self?.windowChanged(change)
        }
        self.target = resolved
        self.anchor = anchor
        self.observation = observation
    }

    private func windowChanged(_ change: ConversationScrollWindowChange) {
        switch change {
        case .moved(let frame):
            guard let target else { return }
            if frame.size != target.windowFrame.size { windowChanged(.resized); return }
            self.target?.windowFrame = frame
        case .resized:
            guard let anchor, let target else { return }
            let wasDelivering = delivering
            resetTarget() // Never deliver at the previous point after resize.
            guard frontmostPID() == target.pid else { return }
            do {
                try locate(for: anchor)
                delivering = wasDelivering
            } catch {
                // Next delivery reports targetChanged; a new gesture can retry.
                resetTarget()
            }
        case .focusChanged, .destroyed:
            resetTarget()
        }
    }
}
