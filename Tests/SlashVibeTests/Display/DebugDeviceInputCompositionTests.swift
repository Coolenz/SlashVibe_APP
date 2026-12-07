import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp

/// Debug input carries the device's debug keys one to a line: the device endpoint receives exactly the keys the lines name.
@Suite
@MainActor
struct DebugDeviceInputCompositionTests {
    @Test
    func theDeviceEndpointReceivesTheDebugKeyEachLineNames() async {
        var sent: [ScreenInputEventKind] = []
        for line in ["switchBoardNext", "  rotateNext  ", "", "notAKey", "pressPrimary"] {
            await DebugDeviceInputComposition.send(line) { sent.append($0) }
        }
        #expect(sent == [.switchBoardNext, .rotateNext, .pressPrimary])
    }
}
