import AppKit
import SlashVibeDeviceProtocols

/// Notifications maintain geometry outside the pixel-delivery path.
enum ConversationScrollWindowChange {
    case moved(CGRect)
    case resized
    case focusChanged
    case destroyed
}

protocol ConversationScrollWindowSubscription: AnyObject {
    func cancel()
}

final class ConversationScrollWindowObserver: ConversationScrollWindowSubscription {
    private var observer: AXObserver?
    private let window: AXUIElement
    private let onChange: @MainActor (ConversationScrollWindowChange) -> Void

    @MainActor
    init(target: ConversationScrollTarget,
         onChange: @escaping @MainActor (ConversationScrollWindowChange) -> Void) throws {
        window = target.window
        self.onChange = onChange
        var created: AXObserver?
        let result = AXObserverCreate(target.pid, { _, _, notification, context in
            guard let context else { return }
            let owner = Unmanaged<ConversationScrollWindowObserver>.fromOpaque(context).takeUnretainedValue()
            // The source is installed only on the main run loop.
            MainActor.assumeIsolated { owner.receive(notification as String) }
        }, &created)
        guard result == .success, let created else {
            throw ConversationScrollTargetResolver.ProbeError.unavailable("Window observation is unavailable")
        }
        observer = created
        let app = AXUIElementCreateApplication(target.pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for (element, notification) in [
            (window, kAXWindowMovedNotification),
            (window, kAXWindowResizedNotification),
            (app, kAXFocusedWindowChangedNotification)
        ] {
            guard AXObserverAddNotification(created, element, notification as CFString, context) == .success else {
                cancel()
                throw ConversationScrollTargetResolver.ProbeError.unavailable("Window change notifications are unavailable")
            }
        }
        // Destruction is additionally observed where the target supports it.
        _ = AXObserverAddNotification(created, window, kAXUIElementDestroyedNotification as CFString, context)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
    }

    @MainActor
    private func receive(_ notification: String) {
        guard observer != nil else { return }
        switch notification {
        case kAXWindowMovedNotification:
            guard let frame = ConversationScrollTargetResolver.frame(window) else {
                onChange(.destroyed)
                return
            }
            onChange(.moved(frame))
        case kAXWindowResizedNotification: onChange(.resized)
        case kAXFocusedWindowChangedNotification: onChange(.focusChanged)
        case kAXUIElementDestroyedNotification: onChange(.destroyed)
        default: break
        }
    }

    func cancel() {
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        self.observer = nil
    }

    deinit { cancel() }
}
