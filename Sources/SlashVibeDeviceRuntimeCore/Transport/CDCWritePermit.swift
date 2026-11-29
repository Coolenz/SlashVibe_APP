import Foundation
import SlashVibeDeviceProtocols
import OSLog

struct CDCWritePermit: Equatable, Sendable {
    let owner: CDCWriteHolder
    let lifecycleEpoch: UInt64
    let ownershipEpoch: UInt64
    let source: ObjectIdentifier
    let generation: UInt64
}
