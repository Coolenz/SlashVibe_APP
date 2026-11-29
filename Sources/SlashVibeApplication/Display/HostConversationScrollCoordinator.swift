import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Scrolls the conversation in the host application as the device requests. The device raises a request only when the joystick direction changes and does not report while held,
/// so there is no renewal here: return-to-center, page change, return to the conversation, or disconnect stop it via the corresponding input or navigation fact.
@MainActor
final class HostConversationScrollCoordinator {
    private struct Gesture {
        let taskID: UInt64
        var snapshotNumber: UInt64
        var direction: USBInputReport.HostScroll
        let anchor: JumpAnchor
        var prepared = false
        var terminal = false
    }
    private let automaticFrames: Bool
    private let port: any HostConversationScrollPort
    private let canScroll: @MainActor (UInt64) -> Bool
    private let log: @Sendable (String, LogLevel) -> Void
    private var gesture: Gesture?
    private var motion = HostConversationScrollMotion()
    private var frameTask: Task<Void, Never>?

    init(port: any HostConversationScrollPort,
         canScroll: @escaping @MainActor (UInt64) -> Bool,
         log: @escaping @Sendable (String, LogLevel) -> Void,
         automaticFrames: Bool = true) {
        self.automaticFrames = automaticFrames
        self.port = port
        self.canScroll = canScroll
        self.log = log
    }

    func receive(_ directive: HostScrollDirective, anchor: JumpAnchor?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        switch directive.direction {
        case .none:
            // A scroll already started winds down with deceleration; one still waiting for takeover to complete is discarded and does not start.
            guard var current = gesture, !current.terminal else { return }
            current.terminal = true
            gesture = current
            if current.prepared { motion.end(now: now) } else { cancelMotion() }
        case .up, .down:
            guard let target = directive.target else { return }
            if var current = gesture, !current.terminal, current.taskID == target.taskID {
                // Continue scrolling the same session: the device may have adopted a newer snapshot midway, and if the direction reverses the leftover of the old direction is dropped.
                current.snapshotNumber = target.snapshotNumber
                if current.direction != directive.direction, current.prepared {
                    motion.begin(Self.direction(directive.direction), now: now)
                }
                current.direction = directive.direction
                gesture = current
                return
            }
            // A scroll of another session replaces the current one; if there is no usable takeover position, do not scroll.
            cancelMotion()
            guard let anchor else {
                log("host scroll start rejected: handoff missing task=\(target.taskID) snapshot=\(target.snapshotNumber)", .warning)
                return
            }
            gesture = Gesture(
                taskID: target.taskID, snapshotNumber: target.snapshotNumber,
                direction: directive.direction, anchor: anchor)
            log("host scroll start admitted task=\(target.taskID) snapshot=\(target.snapshotNumber)", .info)
            startFrames()
        }
    }

    /// Return, new handoff or target loss fences the active gesture.
    func cancel() {
        cancelMotion()
        port.resetTarget()
    }

    func resetSession() {
        cancel()
    }

    func tick(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard var current = gesture else { return }
        guard canScroll(current.taskID) else {
            // A start can arrive while the OS jump is still completing. Keep the
            // gesture, but emit no movement until successful handoff grants access.
            if current.prepared { cancelMotion() }
            return
        }
        do {
            if !current.prepared {
                try port.prepare(for: current.anchor)
                log("host scroll target ready task=\(current.taskID) snapshot=\(current.snapshotNumber)", .info)
                current.prepared = true
                gesture = current
                motion.begin(Self.direction(current.direction), now: now)
            }
            let pixels = motion.advance(now: now)
            if pixels != 0 { try port.scroll(pixels: pixels) }
            if !motion.isActive { cancelMotion() }
        } catch {
            log("host conversation scroll stopped: \(error)", .warning)
            cancelMotion()
        }
    }

    private static func direction(_ direction: USBInputReport.HostScroll) -> HostConversationScrollMotion.Direction {
        direction == .up ? .up : .down
    }

    private func startFrames() {
        guard automaticFrames else { return }
        frameTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tick()
                do { try await Task.sleep(for: .milliseconds(16)) }
                catch { return }
            }
        }
    }

    private func cancelMotion() {
        frameTask?.cancel()
        frameTask = nil
        gesture = nil
        motion.cancel()
        port.clearTarget()
    }
}
