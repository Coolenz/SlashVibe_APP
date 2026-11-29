import Foundation
import SlashVibeDeviceProtocols
import Testing

/// Address 2 `display.mode.read` / `display.mode.set`.
/// Contract: the firmware repo's Mac-side USB integration guide (refactor docs, 11.23), "USB streaming display integration".
@Suite
struct USBDisplayModeControlTests {
    @Test(arguments: [
        (USBDisplayMode.streaming, "streaming"),
        (.agentMonitor, "agent_monitor"),
    ])
    func setCarriesOnlyTheMode(mode: USBDisplayMode, name: String) throws {
        let request = try USBControlMessageRequest(
            id: 3,
            target: USBDisplayModeControl.set.target,
            method: USBDisplayModeControl.set.name,
            args: USBDisplayModeControl.args(for: mode))

        #expect(request.body == Data(
            #"{"id":3,"target":"ESP32P4","method":"display.mode.set","args":{"mode":"\#(name)"}}"#.utf8))
    }

    @Test(arguments: [
        (USBDisplayMode.streaming, "streaming"),
        (.agentMonitor, "agent_monitor"),
    ])
    func repliesReportTheSwitchedMode(mode: USBDisplayMode, name: String) throws {
        let reply = try USBControlMessageCodec.decode(Data(
            #"{"id":3,"target":"ESP32P4","method":"display.mode.set","ok":{"mode":"\#(name)"}}"#.utf8))
        guard case .reply(.ok(let result)) = reply else {
            Issue.record("the reply did not decode as ok")
            return
        }

        #expect(try USBDisplayModeControl.mode(from: result.fields) == mode)
    }

    @Test(arguments: [
        #"{"brightness_percent":80}"#,
        #"{"mode":"cinema"}"#,
        #"{"mode":1}"#,
    ])
    func repliesWithoutAKnownModeAreMalformed(ok: String) throws {
        let fields = try JSONDecoder().decode([String: PluginLinkJSON].self, from: Data(ok.utf8))

        #expect(throws: USBDisplayModeError.malformed) { try USBDisplayModeControl.mode(from: fields) }
    }
}
