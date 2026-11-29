import Darwin
import Foundation
import SlashVibeInfrastructure

/// The simulated device mirror's beam amplitude: feeds the device microphone PCM captured by the host (the same samples the device beam uses).
/// The firmware's beam looks only at the local microphone (1024-sample RMS→dBFS, -60..-18 dB mapped to 0..1, zero after 100 ms with no new samples),
/// and does not look at the host AUDIO_WAVEFORM bars; the algorithm and gating (task pool mirror mode + LISTENING/RECORDING) are in the rendering library's voice_level.c.
final class DeviceWindowVoiceLevel: @unchecked Sendable {
    static let shared = DeviceWindowVoiceLevel()

    private typealias FeedPCM = @convention(c) (UnsafePointer<Int16>?, UInt32, UInt32) -> Int32
    private typealias Tick = @convention(c) () -> Int32
    private struct Symbols {
        let feed: FeedPCM
        let tick: Tick
    }

    /// Same period as the device UI timer (15 ms).
    private static let tickInterval: TimeInterval = 0.015
    private static let lookupRetryInterval: TimeInterval = 1

    private static let queueName = "com.slashvibe.device-window.voice-level"
    private let queue = DispatchQueue(label: DeviceWindowVoiceLevel.queueName, qos: .userInitiated)
    // accessed inside the queue
    private var symbols: Symbols?
    private var disabled = false
    private var nextLookup: TimeInterval = 0
    private var tickerRunning = false
    // accessed inside MainActor
    @MainActor private var timer: Timer?
    @MainActor private var tick: Tick?

    private init() {}

    /// Called synchronously on the capture forwarding task: only enqueues and does not block dictation. `sampleRate` uses the sample rate the capture block carries.
    func ingest(_ pcm: Data, sampleRate: UInt32) {
        queue.async { self.feed(pcm, sampleRate: sampleRate) }
    }

    private func feed(_ pcm: Data, sampleRate: UInt32) {
        let count = pcm.count / MemoryLayout<Int16>.size
        guard count > 0, let symbols = resolvedSymbols() else { return }
        var samples = [Int16](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { pcm.copyBytes(to: $0) }
        _ = samples.withUnsafeBufferPointer { symbols.feed($0.baseAddress, UInt32(count), sampleRate) }
        guard !tickerRunning else { return }
        tickerRunning = true
        let tick = symbols.tick
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.tick = tick
                self.startTicking()
            }
        }
    }

    /// The rendering library is loaded by the simulated device or the Settings page preview; not loaded = there is currently no mirror, and PCM is simply dropped, without loading the library for this.
    private func resolvedSymbols() -> Symbols? {
        if let symbols { return symbols }
        guard !disabled else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextLookup else { return nil }
        nextLookup = now + Self.lookupRetryInterval
        guard let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("libSlashVibeFirmwareScreen.dylib"),
              let library = dlopen(url.path, RTLD_NOW | RTLD_NOLOAD) else { return nil }
        guard let feed = dlsym(library, "nm_screen_voice_pcm"),
              let tick = dlsym(library, "nm_screen_voice_level_tick") else {
            // The packaging contract is broken (old library). Dictation is most likely in progress right now, so do not crash; only disable the amplitude mirror and record once.
            disabled = true
            SlashVibeLog.log("Device window voice level disabled: renderer lacks nm_screen_voice_pcm/nm_screen_voice_level_tick",
                             category: .display, level: .error)
            return nil
        }
        let resolved = Symbols(feed: unsafeBitCast(feed, to: FeedPCM.self), tick: unsafeBitCast(tick, to: Tick.self))
        symbols = resolved
        return resolved
    }

    /// Mirror of the device UI tick: every 15 ms hand the current level to the beam; when PCM has not arrived for over 100 ms, feed 0 and stop the timer.
    @MainActor
    private func startTicking() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickOnce() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tickOnce()
    }

    @MainActor
    private func tickOnce() {
        guard let tick, tick() == 0 else { return }
        timer?.invalidate()
        timer = nil
        queue.async { self.tickerRunning = false }
    }
}
