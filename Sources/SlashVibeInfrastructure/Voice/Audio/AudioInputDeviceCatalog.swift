import CoreAudio
import AVFoundation
import Foundation

public struct AudioInputDeviceDescriptor: Sendable, Equatable, Identifiable {
    public let uid: String
    public let name: String

    public var id: String { uid }

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

public struct NativeInputStreamFormat: Sendable, Equatable {
    public let sampleRate: Double
    public let channelCount: Int
    public let isInterleaved: Bool
    public let bitsPerChannel: UInt32
    public let isFloat: Bool

    public init(
        sampleRate: Double,
        channelCount: Int,
        isInterleaved: Bool,
        bitsPerChannel: UInt32,
        isFloat: Bool
    ) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.isInterleaved = isInterleaved
        self.bitsPerChannel = bitsPerChannel
        self.isFloat = isFloat
    }
}

public enum AudioInputDeviceCatalog {
    public static func availableInputDevices() -> [AudioInputDeviceDescriptor] {
        let defaultUID = defaultInputDevice()?.uid

        return allAudioDeviceIDs()
            .filter { hasChannels($0, scope: kAudioDevicePropertyScopeInput) }
            .compactMap { deviceID in
                guard
                    let uid = deviceUID(for: deviceID),
                    let name = deviceName(for: deviceID)
                else {
                    return nil
                }
                return AudioInputDeviceDescriptor(uid: uid, name: name)
            }
            .sorted { lhs, rhs in
                if lhs.uid == defaultUID { return true }
                if rhs.uid == defaultUID { return false }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    /// Devices with output streams, sorted by name; described with the same scheme as input devices.
    public static func availableOutputDevices() -> [AudioInputDeviceDescriptor] {
        allAudioDeviceIDs()
            .filter { hasChannels($0, scope: kAudioDevicePropertyScopeOutput) }
            .compactMap { deviceID in
                guard
                    let uid = deviceUID(for: deviceID),
                    let name = deviceName(for: deviceID)
                else {
                    return nil
                }
                return AudioInputDeviceDescriptor(uid: uid, name: name)
            }
            .sorted { lhs, rhs in
                lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    public static func defaultInputDevice() -> AudioInputDeviceDescriptor? {
        guard
            let deviceID = defaultInputDeviceID(),
            let uid = deviceUID(for: deviceID),
            let name = deviceName(for: deviceID)
        else {
            return nil
        }

        return AudioInputDeviceDescriptor(uid: uid, name: name)
    }

    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        allAudioDeviceIDs().first { deviceUID(for: $0) == uid }
    }

    public static func nativeInputStreamFormat(deviceID: AudioDeviceID) -> NativeInputStreamFormat? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var streamDescription = AudioStreamBasicDescription()
        var dataSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &dataSize,
            &streamDescription
        )

        guard status == noErr else {
            return nil
        }

        let channelCount = Int(streamDescription.mChannelsPerFrame)
        guard channelCount > 0, streamDescription.mSampleRate > 0 else {
            return nil
        }

        let isFloat = streamDescription.mFormatFlags & kAudioFormatFlagIsFloat != 0
        return NativeInputStreamFormat(
            sampleRate: streamDescription.mSampleRate,
            channelCount: channelCount,
            isInterleaved: streamDescription.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
            bitsPerChannel: streamDescription.mBitsPerChannel,
            isFloat: isFloat
        )
    }

    public static func nativeAVAudioFormat(deviceID: AudioDeviceID) -> AVAudioFormat? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var streamDescription = AudioStreamBasicDescription()
        var dataSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &dataSize,
            &streamDescription
        )

        guard status == noErr else {
            return nil
        }

        return AVAudioFormat(streamDescription: &streamDescription)
    }

    private static func allAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        )

        guard sizeStatus == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = Array(repeating: AudioDeviceID(0), count: count)
        let dataStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        )

        guard dataStatus == noErr else {
            return []
        }

        return deviceIDs
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var deviceID = AudioDeviceID(0)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )

        guard status == noErr, deviceID != 0 else {
            return nil
        }

        return deviceID
    }

    private static func hasChannels(
        _ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        guard sizeStatus == noErr, dataSize > 0 else {
            return false
        }

        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { buffer.deallocate() }

        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &dataSize,
            buffer
        )

        guard status == noErr else {
            return false
        }

        let audioBufferList = UnsafeMutableAudioBufferListPointer(
            buffer.assumingMemoryBound(to: AudioBufferList.self)
        )

        let channelCount = audioBufferList.reduce(into: 0) { result, audioBuffer in
            result += Int(audioBuffer.mNumberChannels)
        }

        return channelCount > 0
    }

    private static func deviceUID(for deviceID: AudioDeviceID) -> String? {
        readStringProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyDeviceUID,
            scope: kAudioObjectPropertyScopeGlobal
        )
    }

    static func deviceName(for deviceID: AudioDeviceID) -> String? {
        readStringProperty(
            objectID: deviceID,
            selector: kAudioObjectPropertyName,
            scope: kAudioObjectPropertyScopeGlobal
        )
    }

    private static func readStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var unmanagedValue: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(
            objectID,
            &address,
            0,
            nil,
            &dataSize,
            &unmanagedValue
        )

        guard status == noErr, let cfString = unmanagedValue?.takeRetainedValue() else {
            return nil
        }

        return cfString as String
    }
}
