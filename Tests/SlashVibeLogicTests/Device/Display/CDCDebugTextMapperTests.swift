import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceProtocols
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct CDCDebugTextMapperTests {
    @Test
    func debugInputMappingKeepsFrozenCommands() {
        let commands: [(ScreenInputEventKind, String)] = [
            (.rotateNext, "KEY DOWN"),
            (.rotatePrevious, "KEY UP"),
            (.switchBoardNext, "KEY RIGHT"),
            (.switchBoardPrevious, "KEY LEFT"),
            (.pressPrimary, "KEY ENTER"),
            (.pressSecondary, "KEY ESCAPE"),
            (.dismissSelected, "KEY ESCAPE"),
        ]

        for (input, command) in commands {
            #expect(CDCDebugTextMapper.debugCommand(for: input) == command)
        }
        #expect(CDCDebugTextMapper.debugCommand(for: .pushToTalkPressed) == nil)
        #expect(CDCDebugTextMapper.debugCommand(for: .pushToTalkReleased) == nil)
    }
}
