import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure

/// Cue sounds for the simulated device window. When to play and what to play is decided by the firmware's feedback service inside the rendering library
/// (apps/dashboard/feedback/, dequeued by `nm_screen_poll_sound_cue`), and the sound is played through the simulated device's speaker
/// (`DevicePluginSpeakerSinkPort`, linear16, 32 kHz, mono), the same outlet as the plugin's speaker PCM.
/// Task status changes and voice start/stop play the firmware's built-in PCM (32 kHz mono, `nm_screen_builtin_sound_samples`,
/// components/sv_sound_feedback/assets); attention/ready/confirm/error on the device go through user-uploaded
/// asset slots, and the mirror has no persistence of those assets, so it stays silent, consistent with a device that has not uploaded assets.
/// Dropped directly when the rendering library is not loaded; when the packaging contract is broken (old library missing symbols), log once and disable.
@MainActor
final class DeviceWindowSound {
    static let shared = DeviceWindowSound()

    /// sv_feedback_cue_t (components/sv_sound_feedback/include/sv_sound_feedback_types.h).
    private enum Cue: Int32 {
        case taskStateChange = 9
        case voiceStart = 10
        case voiceStop = 11
    }

    private typealias PollCue = @convention(c) () -> Int32
    private typealias BuiltinSamples = @convention(c) (Int32, UnsafeMutablePointer<UInt32>?) -> UnsafePointer<Int16>?

    private struct Symbols {
        let poll: PollCue
        let builtin: BuiltinSamples
    }

    private var symbols: Symbols?
    private var disabled = false
    /// Cue sounds are submitted in the order the firmware gives; the next block is handed over after the previous one is submitted.
    private var submission: Task<Void, Never>?

    private init() {}

    /// Called on the device window's render tick; when rendering stops the cue sounds stop too, from the same source as the device picture.
    /// `speaker` is the simulated device's speaker; pass nil when no endpoint has taken over or no speaker is configured, and cue sounds are dropped.
    func poll(speaker: (any DevicePluginSpeakerSinkPort)?) {
        guard let speaker, !disabled, let symbols = resolvedSymbols() else { return }
        while true {
            let raw = symbols.poll()
            guard raw >= 0 else { break }
            guard Cue(rawValue: raw) != nil else { continue } // navigation cues that are silent on the device itself
            var count: UInt32 = 0
            guard let samples = symbols.builtin(raw, &count), count > 0 else { continue } // asset-slot kind: the mirror is silent
            let pcm = Data(bytes: samples, count: Int(count) * MemoryLayout<Int16>.size)
            submission = Task { [previous = submission] in
                await previous?.value
                await speaker.submitSpeakerPCM(pcm)
            }
        }
    }

    /// Same loading convention as DeviceWindowVoiceLevel: resolve only when the library has been loaded with the app.
    private func resolvedSymbols() -> Symbols? {
        if let symbols { return symbols }
        guard !disabled else { return nil }
        guard let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("libSlashVibeFirmwareScreen.dylib"),
              let library = dlopen(url.path, RTLD_NOW | RTLD_NOLOAD) else { return nil }
        guard let poll = dlsym(library, "nm_screen_poll_sound_cue"),
              let builtin = dlsym(library, "nm_screen_builtin_sound_samples") else {
            // The packaging contract is broken (old library). There is no fallback sound source at this point; disable and record once.
            disabled = true
            SlashVibeLog.log("Device window sound disabled: renderer lacks nm_screen_poll_sound_cue/nm_screen_builtin_sound_samples",
                             category: .display, level: .error)
            return nil
        }
        symbols = Symbols(poll: unsafeBitCast(poll, to: PollCue.self),
                          builtin: unsafeBitCast(builtin, to: BuiltinSamples.self))
        return symbols
    }
}
