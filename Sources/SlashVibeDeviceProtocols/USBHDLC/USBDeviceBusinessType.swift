import Foundation

/// First byte of the address 1 device business body: both directions, Mac -> Screen and Screen -> Mac, are registered here.
public enum USBDeviceBusinessType: UInt8, Sendable, Equatable {
    case bindSession = 0x01
    case sessionIdentity = 0x02
    case snapshotFragment = 0x18
    case inputState = 0x19
    case navigationChange = 0x1a
    case userAction = 0x1d
    case userActionResult = 0x28
    case otherDictationResult = 0x29
    case recordingState = 0x2a
    case hostDisplayState = 0x33
    case soundAssetBegin = 0x34
    case soundAssetData = 0x35
    case soundAssetEnd = 0x36
    case soundAssetClear = 0x37
    case soundAssetResult = 0x38
    case snapshotCommitted = 0x7e
    case snapshotRejected = 0x7f
}
