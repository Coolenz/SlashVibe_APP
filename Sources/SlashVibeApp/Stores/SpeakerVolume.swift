import Foundation

/// Device speaker volume (plugin-link-v1 "Speaker channel › Host output"): a single global
/// value set by the user (a slider position in 0…1); when the host forwards plugin PCM it scales the sample amplitude by the gain converted from it. The source of truth is in
/// UserDefaults; the settings page reads and writes it through `@AppStorage`, and the sink reads it
/// directly on each submission via `gain(from:)` on the output queue.
enum SpeakerVolume {
    /// Default slider position 25%: about −24 dB through the square law, so the device prompt tone is quiet by default.
    nonisolated static let defaultValue = 0.25

    /// A missing key uses the default position; out-of-range stored values are clamped back to 0…1.
    nonisolated static func position(from defaults: UserDefaults) -> Double {
        let key = AppPreferenceKeys.DeviceSpeaker.volume
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        let stored = defaults.double(forKey: key)
        return stored.isFinite ? min(max(stored, 0), 1) : defaultValue
    }

    /// Square law (position² → gain): loudness perception is close to logarithmic, and a linear gain would make the lower half of the slider almost imperceptible;
    /// consumer volume controls generally use a power curve, and only professional audio uses dB-linear.
    nonisolated static func gain(fromPosition position: Double) -> Double {
        position * position
    }

    /// The sink's per-submission entry point: read the position and convert it to gain.
    nonisolated static func gain(from defaults: UserDefaults) -> Double {
        gain(fromPosition: position(from: defaults))
    }
}
