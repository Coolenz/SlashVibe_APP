import AppKit
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
public final class ClaudeConversationScrollAdapter: HostConversationScrollPort {
    private var session: (cli: String, gui: String)?
    private var target: ConversationScrollTarget?
    private var observation: (any ConversationScrollWindowSubscription)?
    nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    private let resolve: (String) throws -> ConversationScrollTarget
    private let current: (ConversationScrollTarget, String) -> Bool
    private let send: (Int, CGPoint) throws -> Void
    private let trusted: () -> Bool
    private let observe: (ConversationScrollTarget, @escaping @MainActor () -> Void) throws -> any ConversationScrollWindowSubscription

    public convenience init() {
        self.init(resolve: { try ClaudeConversationScrollTargetResolver().resolve(guiSessionID: $0) },
                  current: { ClaudeConversationScrollTargetResolver().isCurrent($0, guiSessionID: $1) },
                  send: { pixels, point in
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: Int32(clamping: -pixels), wheel2: 0, wheel3: 0) else {
                throw HostConversationScrollError.eventCreationFailed
            }
            event.location = point
            event.flags = []
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.post(tap: .cgSessionEventTap)
        }, trusted: { AXIsProcessTrusted() }, observe: { target, changed in
            try ConversationScrollWindowObserver(target: target) { _ in changed() }
        })
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetTarget() }
        }
    }

    init(resolve: @escaping (String) throws -> ConversationScrollTarget,
         current: @escaping (ConversationScrollTarget, String) -> Bool,
         send: @escaping (Int, CGPoint) throws -> Void, trusted: @escaping () -> Bool,
         observe: @escaping (ConversationScrollTarget, @escaping @MainActor () -> Void) throws -> any ConversationScrollWindowSubscription) {
        self.resolve = resolve
        self.current = current
        self.send = send
        self.trusted = trusted
        self.observe = observe
    }

    public func bind(cliSessionID: String, guiSessionID: String) {
        resetTarget()
        session = (cliSessionID, guiSessionID)
    }

    public func prepare(for anchor: JumpAnchor) throws(HostConversationScrollError) {
        resetTarget()
        guard case .application(.claudeDesktopSession(let id)) = anchor else { throw .unsupportedHost }
        guard trusted() else { throw .permissionMissing }
        guard let session, session.cli == id, !session.gui.isEmpty else { throw .targetUnavailable }
        do {
            let target = try resolve(session.gui)
            guard current(target, session.gui) else { throw HostConversationScrollError.targetChanged }
            self.target = target
            observation = try observe(target) { [weak self] in
                self?.resetTarget()
            }
        } catch {
            resetTarget()
            throw .targetUnavailable
        }
    }

    public func scroll(pixels: Int) throws(HostConversationScrollError) {
        guard pixels != 0 else { return }
        guard let target, let session, trusted(), current(target, session.gui) else {
            resetTarget()
            throw .targetChanged
        }
        do { try send(pixels, target.point) }
        catch { resetTarget(); throw .eventCreationFailed }
    }

    public func clearTarget() { resetTarget() }

    public func resetTarget() {
        target = nil
        observation?.cancel()
        observation = nil
    }

    deinit {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }
}
