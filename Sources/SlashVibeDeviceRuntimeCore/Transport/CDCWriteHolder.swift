import Foundation
import SlashVibeDeviceProtocols
import OSLog

enum CDCWriteHolder: Equatable, Sendable {
    case runtime
    case maintenance(UUID)
    case disconnected
}
