import Foundation
import SlashVibeDeviceProtocols
import Testing

/// Body of the TX battery sample: the `ok` member of a read and the `event` member of a change event share the same layout.
/// Firmware: `battery_json` and `sv_ctl1_stream_try_event` in `components/sv_hostlink/src/control/runtime/ctl1_mic.c`.
@Suite
struct USBTXBatteryTests {
    @Test
    func aReadReplyAndAChangeEventCarryTheSameSampleLayout() throws {
        let sample = #"{"freshness":"fresh","valid":true,"percent":42,"charging":true,"external_power":true,"age_ms":19000}"#

        let reply = try USBControlMessageCodec.decode(Data(
            #"{"id":3,"target":"TX","method":"status.battery.read","ok":\#(sample)}"#.utf8))
        let event = try USBControlMessageCodec.decode(Data(
            #"{"id":0,"target":"TX","method":"status.battery.changed","seq":7,"event":\#(sample)}"#.utf8))

        let expected = USBTXBattery(
            freshness: .fresh, isValid: true, percent: 42,
            isCharging: true, hasExternalPower: true, ageMilliseconds: 19_000)
        guard case .reply(.ok(let result)) = reply else {
            Issue.record("the read reply did not decode as ok")
            return
        }
        guard case .event(let announcement) = event else {
            Issue.record("the announcement did not decode as an event")
            return
        }
        #expect(result.target == .controller && result.method == USBTXBatteryControl.read.name)
        #expect(announcement.target == USBTXBatteryControl.changedEvent.target)
        #expect(announcement.method == USBTXBatteryControl.changedEvent.name)
        #expect(try USBTXBattery(fields: result.fields) == expected)
        #expect(try USBTXBattery(fields: announcement.fields) == expected)
    }

    @Test
    func everyShapeTheDeviceEmitsDecodes() throws {
        // Stale samples may still carry the last valid percentage.
        #expect(try sample(#"{"freshness":"stale","valid":true,"percent":42,"charging":false,"external_power":false,"age_ms":15001}"#)
            == USBTXBattery(freshness: .stale, isValid: true, percent: 42,
                            isCharging: false, hasExternalPower: false, ageMilliseconds: 15_001))
        // An invalid measurement has no percentage.
        #expect(try sample(#"{"freshness":"fresh","valid":false,"charging":false,"external_power":false,"age_ms":0}"#)
            == USBTXBattery(freshness: .fresh, isValid: false, percent: nil,
                            isCharging: false, hasExternalPower: false, ageMilliseconds: 0))
        #expect(try sample(#"{"freshness":"no_sample","valid":false}"#)
            == USBTXBattery(freshness: .noSample, isValid: false, percent: nil,
                            isCharging: false, hasExternalPower: false, ageMilliseconds: nil))
    }

    @Test(arguments: [
        // A valid measurement always carries its percentage.
        #"{"freshness":"fresh","valid":true,"charging":false,"external_power":false,"age_ms":0}"#,
        // 255 is P4's unknown sentinel for an invalid measurement, never a percentage.
        #"{"freshness":"fresh","valid":false,"percent":255,"charging":false,"external_power":false,"age_ms":0}"#,
        #"{"freshness":"fresh","valid":true,"percent":101,"charging":false,"external_power":false,"age_ms":0}"#,
        #"{"freshness":"fresh","valid":true,"percent":42.5,"charging":false,"external_power":false,"age_ms":0}"#,
        #"{"freshness":"fresh","valid":true,"percent":42,"external_power":false,"age_ms":0}"#,
        #"{"freshness":"fresh","valid":true,"percent":42,"charging":false,"external_power":false,"age_ms":-1}"#,
        #"{"freshness":"expired","valid":true,"percent":42,"charging":false,"external_power":false,"age_ms":0}"#,
        #"{"freshness":"no_sample","valid":true}"#,
    ])
    func bodiesOutsideTheLayoutAreRejected(body: String) {
        #expect(throws: USBTXBatteryError.malformed, "\(body)") { try sample(body) }
    }

    private func sample(_ body: String) throws -> USBTXBattery {
        try USBTXBattery(fields: JSONDecoder().decode([String: PluginLinkJSON].self, from: Data(body.utf8)))
    }
}
