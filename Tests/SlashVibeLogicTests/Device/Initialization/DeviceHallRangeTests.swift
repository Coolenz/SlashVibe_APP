import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct DeviceHallRangeTests {
    @Test(arguments: [
        ("", nil), (" ", nil), ("0", nil), ("000", nil), ("15", nil), (" 15\n", nil),
        ("1", 1), ("30", 30), ("3290", 3290),
    ])
    func parsesInputOrDefault(input: String, millivolts: Int?) throws {
        let parsed = try DeviceHallRange(input: input)
        if let millivolts {
            #expect(parsed.millivolts == millivolts)
        } else {
            #expect(parsed == .default)
        }
    }

    @Test(arguments: ["-1", "3291", "+30", "1.5", "30 mV", "0x1E", "1e2", "\u{FF13}\u{FF10}" /* full-width "30" */, "3 0", "9999999999999999999999999"])
    func invalidInput(_ input: String) {
        #expect(throws: DeviceInitializationError.invalidHallRange) { try DeviceHallRange(input: input) }
    }

    @Test(arguments: [-1, 3291, Int.max, Int.min])
    func numericCallersCannotBypassValidation(_ value: Int) {
        #expect(throws: DeviceInitializationError.invalidHallRange) { try DeviceHallRange(millivolts: value) }
    }
}
