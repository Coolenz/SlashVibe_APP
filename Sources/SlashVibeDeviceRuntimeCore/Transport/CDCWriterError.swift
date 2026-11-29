import Foundation
import SlashVibeDeviceProtocols
import OSLog

enum CDCWriterError: Error, Equatable {
    case waiterCapacityExceeded
    case invalidBatch
}
