import SlashVibeDomain
import Testing

/// The dictation microphone policy (docs/adr/0013-dictation-microphone-policy.md "Decision"): what each stored value means after
/// the policies replaced the input selection, and which triggers each policy routes to the device microphone.
@Suite
struct DictationMicrophonePolicyTests {
    /// A value written before the policies existed is read as the policy that behaves as it did: the default and "system default" followed
    /// the trigger, "automatic" and the USB microphone preferred the device; a value that names no policy is a Mac input device's identifier.
    @Test(arguments: [
        (nil, DictationMicrophonePolicy.automatic),
        ("__system_default__", .automatic),
        ("__auto__", .automatic),
        ("__slashvibe_automatic__", .preferDevice),
        ("__slashvibe_uac__", .preferDevice),
        ("__prefer_device__", .preferDevice),
        ("__system__", .systemOnly),
    ] as [(String?, DictationMicrophonePolicy)])
    func storedValueNamesThePolicyThatBehavesAsItDid(storedValue: String?, expected: DictationMicrophonePolicy) {
        #expect(DictationMicrophonePolicy(storedValue: storedValue) == expected)
    }

    @Test(arguments: ["audio-device-uid", "__removed_option__"] as [String])
    func deviceIdentifierNamesNoPolicy(storedValue: String) {
        #expect(DictationMicrophonePolicy(storedValue: storedValue) == nil)
    }

    /// Policy table of the decision: (Mac trigger uses the device microphone, a key on the device uses the device microphone).
    @Test(arguments: [
        (DictationMicrophonePolicy.automatic, false, true),
        (.preferDevice, true, true),
        (.systemOnly, false, false),
    ] as [(DictationMicrophonePolicy, Bool, Bool)])
    func eachPolicyRoutesTheTriggersAsDecided(policy: DictationMicrophonePolicy, macTriggerUsesDevice: Bool,
                                              deviceKeyUsesDevice: Bool) {
        #expect(policy.usesDeviceMicrophoneForMacTriggers == macTriggerUsesDevice)
        #expect(policy.letsDeviceKeyChooseMicrophone == deviceKeyUsesDevice)
    }
}
