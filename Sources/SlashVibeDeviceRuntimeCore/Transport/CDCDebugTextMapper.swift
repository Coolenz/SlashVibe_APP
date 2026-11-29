import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

enum CDCDebugTextMapper {
    static func debugCommand(for input: ScreenInputEventKind) -> String? {
        switch input {
        case .rotateNext: "KEY DOWN"
        case .rotatePrevious: "KEY UP"
        case .switchBoardNext: "KEY RIGHT"
        case .switchBoardPrevious: "KEY LEFT"
        case .pressPrimary: "KEY ENTER"
        case .pressSecondary, .dismissSelected: "KEY ESCAPE"
        case .pushToTalkPressed, .pushToTalkReleased: nil
        }
    }

    /// Resource-evidence commands for device inspection. The device replies `SVDBG:UI_ASSETS` and two `SVDBG:UI_OTA` lines, plus `SVDBG:OTA_HEALTH`
    /// and `SVDBG:PART`; inspection takes only the first two kinds, and partition and health come from the control message at address 2.
    static let resourceEvidenceCommand = "SVDBG:STATUS OTA"
    /// Text diagnostic commands. Replies at address 4 arrive in send order, so the inspection batch ends with `inspectionTerminatorCommand`.
    static let screenDebugDiagnosticCommands = [
        "SVDBG:STATUS", "SVDBG:UI INPUT", "SVDBG:UI DEBUG", "SVDBG:UI STATUS", "SVDBG:HOSTLINK STATUS",
    ]
    static let inspectionTerminatorCommand = "SVDBG:ID"
    static let firmwareRestartCommand = "SVDBG:RESTART"
    /// TXUSB presence query; see `CDCTXUSBStatusHandler` for the reply.
    static let txUSBStatusCommand = "SVDBG:TXUSB STATUS"

    /// Batch of text commands the device inspection sends at address 4.
    static func inspectionCommands(includeDiagnostics: Bool) -> [String] {
        [resourceEvidenceCommand]
            + (includeDiagnostics ? screenDebugDiagnosticCommands : [])
            + [inspectionTerminatorCommand]
    }
}
