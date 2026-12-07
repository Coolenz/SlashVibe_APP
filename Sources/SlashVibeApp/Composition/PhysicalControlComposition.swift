import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

@MainActor
enum PhysicalControlComposition {
    struct Result {
        let pushToTalkSource: OnScreenPushToTalkSource
        let globalShortcutSource: GlobalShortcutToggleSource
        let rightCommandSource: GlobalRightCommandPushToTalkSource
        let rotaryTestSource: GlobalRotaryKeyTestSource
        let physicalControlSource: MergedPhysicalControlEventSource
        let audioInputSettingsStore: AudioInputSettingsStore
        let audioInputRoutingDiagnosticsStore: AudioInputRoutingDiagnosticsStore
        let audioInputSource: SwitchableAudioInputSource
        /// The dictation device microphone follows the device endpoint (ADR 0008 decision 11): the Screen voice key and dictation with the SlashVibe
        /// microphone selected take their audio from here. The composition root connects the endpoint stream to it.
        let deviceMicrophone: ActiveDeviceAudio
        /// Capture source for plugin microphone dispatch: the device's UAC2 microphone (`deviceMic`), outputting 16 kHz mono linear16.
        let pluginDeviceMicAudioInputSource: any AudioInputSource
        /// Capture source for plugin microphone dispatch: the Mac's current default input (`systemMic`), outputting 16 kHz mono linear16.
        let pluginSystemMicAudioInputSource: any AudioInputSource
    }

    /// - Parameter simulatedAudio: the simulated device's microphone and speaker; nil when the host does not provide a simulated device.
    static func make(simulatedAudio: SimulatedDeviceAudio? = nil) -> Result {
        let pushToTalkSource = OnScreenPushToTalkSource()
        let globalShortcutSource = GlobalShortcutToggleSource()
        let rightCommandSource = GlobalRightCommandPushToTalkSource()
        let rotaryTestSource = GlobalRotaryKeyTestSource()
        let physicalControlSource = MergedPhysicalControlEventSource(sources: [
            pushToTalkSource,
            globalShortcutSource,
            rightCommandSource,
            rotaryTestSource
        ])
        let audioInputSettingsStore = AudioInputSettingsStore(defaults: AppPreferenceStore.current)
        let audioInputRoutingDiagnosticsStore = AudioInputRoutingDiagnosticsStore()
        let uacAudioInputSource = UACAudioInputSource(
            targetSampleRateProvider: {
                SpeechSettingsSnapshot.storedSampleRate(from: AppPreferenceStore.current)
            }
        )
        // The simulated device mirror's beam amplitude follows the device microphone: every block captured by dictation is copied on a side path, and the dictation chain is unchanged.
        // The real device and simulated device each have their own device microphone hooked up, and whichever is capturing is followed.
        let voiceLevelObserver: @Sendable (AudioChunk) -> Void = { chunk in
            DeviceWindowVoiceLevel.shared.ingest(chunk.data, sampleRate: UInt32(chunk.format.sampleRate))
        }
        uacAudioInputSource.setPCMObserver(voiceLevelObserver)
        let simulatedDeviceMicrophone = simulatedAudio?.makeMicrophone(
            outputSampleRateProvider: {
                SpeechSettingsSnapshot.storedSampleRate(from: AppPreferenceStore.current)
            })
        simulatedDeviceMicrophone?.setPCMObserver(voiceLevelObserver)
        let systemAudioInputSource = SystemMicCaptureSource(
            preferredDeviceUIDProvider: {
                guard let selectedUID = AudioInputSettingsStore.preferredDeviceUID(from: AppPreferenceStore.current) else {
                    return nil
                }
                // A failed UAC session must fall back to the system/default input,
                // rather than binding the same UAC device a second time.
                if let uacDevice = SlashVibeUACDeviceCatalog.slashVibeUACDevice(),
                   selectedUID == uacDevice.uid {
                    return nil
                }
                return selectedUID
            },
            targetSampleRateProvider: {
                // Synced with voice settings: session.start declares the same source, avoiding a mismatch between byte rate and declared rate
                SpeechSettingsSnapshot.storedSampleRate(from: AppPreferenceStore.current)
            }
        )
        // The dictation device microphone follows the endpoint: for the real device it is its UAC microphone, for the simulated device the selected input device.
        let deviceMicrophone = ActiveDeviceAudio(
            physicalMicrophone: uacAudioInputSource,
            physicalSpeaker: nil,
            simulatedMicrophone: simulatedDeviceMicrophone)
        let audioInputSource = SwitchableAudioInputSource(
            systemAudioInputSource: systemAudioInputSource,
            uacAudioInputSource: deviceMicrophone,
            prefersUACProvider: {
                if AudioInputSettingsStore.microphonePolicy(from: AppPreferenceStore.current).usesDeviceMicrophoneForMacTriggers {
                    return true
                }
                // A device identifier that names the device's own USB microphone means the device microphone.
                guard let selectedUID = AudioInputSettingsStore.preferredDeviceUID(from: AppPreferenceStore.current),
                      let uacDevice = SlashVibeUACDeviceCatalog.slashVibeUACDevice()
                else {
                    return false
                }
                return selectedUID == uacDevice.uid
            },
            forcesDeviceMicrophoneForScreenKeyProvider: {
                AudioInputSettingsStore.microphonePolicy(from: AppPreferenceStore.current).letsDeviceKeyChooseMicrophone
            },
            isUACAvailableProvider: {
                SlashVibeUACDeviceCatalog.slashVibeUACDevice() != nil
            },
            uacDeviceUIDProvider: {
                SlashVibeUACDeviceCatalog.slashVibeUACDevice()?.uid
            },
            systemDeviceUIDProvider: {
                AudioInputSettingsStore.preferredDeviceUID(from: AppPreferenceStore.current)
            },
            outputSampleRateProvider: {
                SpeechSettingsSnapshot.storedSampleRate(from: AppPreferenceStore.current)
            },
            diagnosticsSink: { [audioInputRoutingDiagnosticsStore] snapshot in
                Task { @MainActor in
                    audioInputRoutingDiagnosticsStore.ingest(snapshot)
                }
            }
        )
        // Plugin microphone dispatch capture and dictation capture each open the device microphone, and the system audio service reuses the same device;
        // the output sample rate is fixed to the subscription format and does not change with voice settings.
        let pluginDeviceMicAudioInputSource = UACAudioInputSource(targetSampleRateProvider: { 16_000 })
        // Without specifying a device it follows the macOS default input and is not bound; the dictation "audio source" setting governs dictation only.
        let pluginSystemMicAudioInputSource = SystemMicCaptureSource(targetSampleRateProvider: { 16_000 })

        return Result(
            pushToTalkSource: pushToTalkSource,
            globalShortcutSource: globalShortcutSource,
            rightCommandSource: rightCommandSource,
            rotaryTestSource: rotaryTestSource,
            physicalControlSource: physicalControlSource,
            audioInputSettingsStore: audioInputSettingsStore,
            audioInputRoutingDiagnosticsStore: audioInputRoutingDiagnosticsStore,
            audioInputSource: audioInputSource,
            deviceMicrophone: deviceMicrophone,
            pluginDeviceMicAudioInputSource: pluginDeviceMicAudioInputSource,
            pluginSystemMicAudioInputSource: pluginSystemMicAudioInputSource
        )
    }
}
