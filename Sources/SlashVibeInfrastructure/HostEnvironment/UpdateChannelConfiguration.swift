import Foundation
import SlashVibeDomain

/// The update channel is injected via Info.plist from Config/Environments/*.xcconfig, from the same
/// file and source as the backend origin: swapping the environment file swaps endpoint and channel together, so the two never drift apart.
/// A missing or invalid configuration is a build-contract error and does not fall back to a default channel.
public enum UpdateChannelConfiguration {
    public static var buildChannel: UpdateChannel {
        let raw = Bundle.main.infoDictionary?["SlashVibeUpdateChannel"] as? String
        guard let channel = resolvedChannel(rawValue: raw) else {
            preconditionFailure(
                "Invalid update channel: \(raw ?? "missing"). Check Config/Environments/*.xcconfig and the built Info.plist.")
        }
        return channel
    }

    /// Accepts only channel names known to UpdateChannel; rejects empty strings and unexpanded build variables.
    static func resolvedChannel(rawValue: String?) -> UpdateChannel? {
        guard let rawValue, !rawValue.isEmpty, !rawValue.contains("$(") else { return nil }
        return UpdateChannel(rawValue: rawValue)
    }
}
