import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

@Suite("UpdateChannelConfiguration")
struct UpdateChannelConfigurationTests {

    @Test(arguments: ["qas", "prod"])
    func resolvesKnownChannels(rawValue: String) {
        #expect(UpdateChannelConfiguration.resolvedChannel(rawValue: rawValue) == UpdateChannel(rawValue: rawValue))
    }

    /// Missing, empty and unexpanded build variables are not channels; "dev" is a build grade and "release" is an out-of-vocabulary value,
    /// and neither is in the channel enum (the channel vocabulary is aligned with the build grade: qas | prod).
    @Test(arguments: [
        nil,
        "",
        "$(SLASHVIBE_UPDATE_CHANNEL)",
        "dev",
        "QAS",
        "release",
    ])
    func rejectsMissingUnexpandedAndUnknownValues(rawValue: String?) {
        #expect(UpdateChannelConfiguration.resolvedChannel(rawValue: rawValue) == nil)
    }
}
