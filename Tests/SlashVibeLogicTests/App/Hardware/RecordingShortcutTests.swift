import Carbon.HIToolbox
import Testing
import SlashVibeInfrastructure

@Suite("RecordingShortcut")
struct RecordingShortcutTests {
    @Test
    func fixedShortcutIsControlOptionCommandR() {
        #expect(RecordingShortcut.keyCode == UInt32(kVK_ANSI_R))
        #expect(RecordingShortcut.modifiers == UInt32(controlKey | optionKey | cmdKey))
    }
}
