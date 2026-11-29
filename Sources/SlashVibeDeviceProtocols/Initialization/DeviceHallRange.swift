import Foundation
import SlashVibeDomain

/// Normalized ADC voltage deviation from the closed-position baseline, not distance.
public struct DeviceHallRange: Sendable, Equatable {
    public static let `default` = DeviceHallRange()
    public let millivolts: Int

    private init() { millivolts = 15 }

    public init(millivolts: Int) throws {
        guard (0...3290).contains(millivolts) else { throw DeviceInitializationError.invalidHallRange }
        self.millivolts = millivolts == 0 ? 15 : millivolts
    }

    public init(input: String) throws {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { self = .default; return }
        guard text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(text) else {
            throw DeviceInitializationError.invalidHallRange
        }
        try self.init(millivolts: value)
    }
}
