import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
final class HostSessionHandoffCoordinator {
    private struct PendingReturn {
        let id: UUID
        let action: ScreenSemanticInteractionAction
        let bindingGeneration: EndpointBindingGeneration?
        let anchor: JumpAnchor
        let processIdentifier: pid_t?
        var taskID: UInt64 { action.taskID }
        var jumpCompleted: Bool
        var jumpFailed: Bool
        var returnRequested: Bool
        var navigationCurrent: Bool
    }

    /// An open from the device has a result: `taken` being true means the host has taken over this session.
    typealias OpenSettledHandler = @MainActor (
        _ action: ScreenSemanticInteractionAction, _ bindingGeneration: EndpointBindingGeneration, _ taken: Bool
    ) -> Void

    private let onJumpCompleted: @MainActor (JumpAnchor) -> Void
    private let onOpenSettled: OpenSettledHandler
    private let externalAppFocus: (any HostApplicationFocusPort)?
    private let jumpPort: (any JumpAnchorExecutionPort)?
    private let log: @Sendable (String, LogLevel) -> Void
    private var pendingReturn: PendingReturn?
    private var jumpTask: Task<Void, Never>?

    init(
        externalAppFocus: (any HostApplicationFocusPort)?,
        jumpPort: (any JumpAnchorExecutionPort)?,
        log: @escaping @Sendable (String, LogLevel) -> Void,
        onJumpCompleted: @escaping @MainActor (JumpAnchor) -> Void = { _ in },
        onOpenSettled: @escaping OpenSettledHandler = { _, _, _ in }
    ) {
        self.externalAppFocus = externalAppFocus
        self.jumpPort = jumpPort
        self.log = log
        self.onJumpCompleted = onJumpCompleted
        self.onOpenSettled = onOpenSettled
    }

    var canOpen: Bool { jumpPort != nil }

    func open(
        action: ScreenSemanticInteractionAction,
        anchor: JumpAnchor,
        bindingGeneration: EndpointBindingGeneration?
    ) {
        guard let jumpPort else { return }
        let origin: pid_t?
        if let pendingReturn, !pendingReturn.jumpFailed {
            origin = pendingReturn.processIdentifier
        } else {
            do {
                origin = try externalAppFocus?.captureExternalProcessIdentifier(beforeOpening: anchor)
            } catch {
                origin = nil
                log("could not capture Screen return app: \(error)", .warning)
            }
        }
        let id = UUID()
        pendingReturn = PendingReturn(
            id: id,
            action: action,
            bindingGeneration: bindingGeneration,
            anchor: anchor,
            processIdentifier: origin,
            jumpCompleted: false,
            jumpFailed: false,
            returnRequested: false,
            navigationCurrent: true
        )
        let previousJump = jumpTask
        jumpTask = Task { [weak self] in
            // OS navigation can finish after a newer Screen command arrives.
            // Serialize jumps so returning cannot be followed by an older jump.
            await previousJump?.value
            guard let self, self.pendingReturn?.id == id else { return }
            do {
                try await jumpPort.open(anchor)
                if let opened = self.completeJump(id) {
                    self.settleOpen(opened, taken: true)
                }
                self.log("opened host session from Screen detail", .info)
            } catch {
                if let opened = self.cancel(id) {
                    self.settleOpen(opened, taken: false)
                }
                self.log("failed to open host session from Screen detail: \(error)", .warning)
            }
        }
    }

    func scrollAnchor(taskID: UInt64, requireCompleted: Bool) -> JumpAnchor? {
        guard let pending = pendingReturn, pending.navigationCurrent,
              !pending.returnRequested, !pending.jumpFailed,
              pending.taskID == taskID,
              !requireCompleted || pending.jumpCompleted else { return nil }
        return pending.anchor
    }

    /// Screen keeps the detail card visible after opening its host conversation.
    /// That successful handoff uses ordinary paste + explicit confirmation, not direct IPC.
    func voiceInputTarget(for taskID: UInt64) -> VoiceTarget? {
        guard let pending = pendingReturn, pending.navigationCurrent, pending.taskID == taskID else { return nil }
        guard pending.jumpCompleted, !pending.jumpFailed, !pending.returnRequested else { return .unresolvedDetail }
        return .focusedInput
    }

    func shouldBlockVoiceStart(taskID: UInt64?, activity: DisplayVoiceActivity) -> Bool {
        guard activity == .idle || activity == .failed, let taskID else { return false }
        return voiceInputTarget(for: taskID) == .unresolvedDetail
    }

    /// Returns true when navigation revokes host input ownership. Keep the
    /// return identity until ReturnHostSession arrives, even if navigation wins the race.
    @discardableResult
    func observeNavigation(_ state: DisplayNavigationState) -> Bool {
        guard var pending = pendingReturn, pending.navigationCurrent else { return false }
        if state.page != .detail || state.detailTaskID != pending.taskID {
            pending.navigationCurrent = false
        }
        // Keep the return anchor: LIST navigation can arrive before ReturnHostSession.
        pendingReturn = pending
        return !pending.navigationCurrent
    }

    /// Match the handoff identity independently of scroll permission: navigation
    /// may already have revoked input before the explicit return reaches Mac.
    /// A return only ends the open it names: same task, same operation number.
    /// The return may arrive with any snapshot sequence the device applied since the handoff.
    @discardableResult
    func requestReturn(_ action: ScreenSemanticInteractionAction) -> Bool {
        guard var pending = pendingReturn,
              pending.taskID == action.taskID,
              pending.action.operationNumber == action.operationNumber else {
            log("ignored Screen host-session return: no matching successful handoff", .debug)
            return false
        }
        if pending.jumpFailed {
            pendingReturn = nil
            return true
        }
        if !pending.jumpCompleted {
            pending.returnRequested = true
            pendingReturn = pending
            return true
        }
        pendingReturn = nil
        restore(processIdentifier: pending.processIdentifier)
        return true
    }

    func reset() {
        pendingReturn = nil
    }

    /// Only an open sent by the device has a result to reply with; actions from the simulated screen have no operation number.
    private func settleOpen(_ pending: PendingReturn, taken: Bool) {
        guard pending.action.kind == .openHostSession, pending.action.operationNumber != 0,
              let bindingGeneration = pending.bindingGeneration else { return }
        onOpenSettled(pending.action, bindingGeneration, taken)
    }

    private func completeJump(_ id: UUID) -> PendingReturn? {
        guard var pending = pendingReturn, pending.id == id else { return nil }
        jumpTask = nil
        if pending.returnRequested {
            pendingReturn = nil
            restore(processIdentifier: pending.processIdentifier)
        } else {
            pending.jumpCompleted = true
            pendingReturn = pending
            if pending.navigationCurrent {
                onJumpCompleted(pending.anchor)
            }
        }
        return pending
    }

    private func cancel(_ id: UUID) -> PendingReturn? {
        guard var pending = pendingReturn, pending.id == id else { return nil }
        pending.jumpFailed = true
        pendingReturn = pending
        jumpTask = nil
        return pending
    }

    private func restore(processIdentifier: pid_t?) {
        guard let processIdentifier else { return }
        guard let externalAppFocus else { return }
        do {
            try externalAppFocus.activate(processIdentifier: processIdentifier)
            log("restored application after Screen ended host control", .info)
        } catch {
            log("failed to restore application after Screen ended host control: \(error)", .warning)
        }
    }
}
