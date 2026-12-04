import Foundation
import SlashVibeDeviceProtocols

/// Retry timer after a CGEvent tap install failure.
///
/// The two global event sources (push-to-talk / rotary test) share the same retry cadence: retry the install every 2s until
/// it succeeds. The timer is held by this object; the caller releases it with `cancel()` in `deinit` / the stop path.
final class CGEventTapInstallRetry {
    private var timer: Timer?

    func schedule(retry: @escaping @Sendable () -> Void) {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            retry()
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }
}
