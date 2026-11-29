import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Single-click and double-click detection for Screen KEY3, owned by `ScreenInputRouter`.
@MainActor
public final class Button3GestureCoordinator {
    private let clock: any SleepClock
    private let singleClick: @MainActor () -> Void
    private let doubleClick: @MainActor () -> Void
    private var held = false
    private var pendingSingle = false
    private var secondPress = false
    private var decision: Task<Void, Never>?

    public init(clock: any SleepClock = ContinuousSleepClock(),
                singleClick: @escaping @MainActor () -> Void,
                doubleClick: @escaping @MainActor () -> Void) {
        self.clock = clock
        self.singleClick = singleClick
        self.doubleClick = doubleClick
    }

    deinit { decision?.cancel() }

    public func press() {
        guard !held else { return }
        held = true
        secondPress = pendingSingle
        if secondPress {
            decision?.cancel()
            decision = nil
            pendingSingle = false
        }
    }

    public func release() {
        guard held else { return }
        held = false
        if secondPress {
            secondPress = false
            doubleClick()
            return
        }
        pendingSingle = true
        decision = Task { [weak self, clock] in
            do { try await clock.sleep(for: .milliseconds(350)) }
            catch { return }
            guard !Task.isCancelled, let self, self.pendingSingle else { return }
            self.pendingSingle = false
            self.decision = nil
            self.singleClick()
        }
    }

    public func reset() {
        decision?.cancel()
        decision = nil
        held = false
        pendingSingle = false
        secondPress = false
    }
}
