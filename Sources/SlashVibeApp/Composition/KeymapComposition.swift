import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

extension FileKeymapStore: @retroactive KeymapFileStore {}

/// Keymap assembly: `keymap.json` storage, the frontmost app, and actions that do not go through the device router (switch window, open SlashVibe, step strings).
@MainActor
enum KeymapComposition {
    static func makeCoordinator() -> KeymapCoordinator {
        let coordinator = KeymapCoordinator(store: FileKeymapStore()) { message in
            SlashVibeLog.log(message, category: .display, level: .info)
        }
        coordinator.start()
        return coordinator
    }

    static func frontmostApplication() -> String? {
        KeymapStepPerformer.frontmostBundleIdentifier()
    }

    static func actionHandler(voiceCoordinator: VoiceSessionCoordinator) -> @MainActor (KeymapAction) -> Void {
        { action in
            switch action {
            case .builtin(.windowNext):
                voiceCoordinator.routePhysicalControlEvent(PhysicalControlEvent(source: .screen, kind: .switchBoardNext))
            case .builtin(.windowPrevious):
                voiceCoordinator.routePhysicalControlEvent(PhysicalControlEvent(source: .screen, kind: .switchBoardPrevious))
            case .builtin(.openSlashVibe):
                HomeWindowOpener.requestOpen()
            case .builtin:
                // Speak, confirm, cancel, and undo are handled by the device router and do not reach here.
                break
            case .steps(let steps):
                stepRunner.run(steps)
            }
        }
    }

    /// Step strings execute serially; a new string cancels the old one.
    private static let stepRunner = KeymapStepRunner(perform: perform) { message in
        SlashVibeLog.log(message, category: .display, level: .warning)
    }

    private static func perform(_ step: KeymapStep) async -> String? {
        let outcome: KeymapStepPerformer.Outcome
        switch step {
        case .shortcut(let shortcut):
            outcome = KeymapStepPerformer.pressShortcut(keyCode: shortcut.keyCode, modifiers: modifiers(shortcut))
        case .text(let text):
            outcome = KeymapStepPerformer.typeText(text)
        case .openApp(let app):
            outcome = await KeymapStepPerformer.openApp(app)
        case .openURL(let url):
            outcome = KeymapStepPerformer.openURL(url)
        case .wait(let seconds):
            do { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))) } catch { return "cancelled during wait" }
            outcome = .done
        case .script(let script):
            return await runScript(script)
        }
        return outcome == .done ? nil : "\(outcome)"
    }

    /// The script runs to completion before the next step; a non-zero exit or timeout returns a reason (written to the step string's warning log), and later steps are not executed.
    private static func runScript(_ script: KeymapScript) async -> String? {
        let language: KeymapScriptRunner.Language
        switch script.language {
        case .applescript: language = .applescript
        case .javascript: language = .javascript
        case .shell: language = .shell
        }
        switch await KeymapScriptRunner.run(script.source, language: language) {
        case .finished(let status, let output):
            if status == 0 {
                if !output.isEmpty {
                    SlashVibeLog.log("keymap \(script.language.rawValue) output: \(output)", category: .display, level: .info)
                }
                return nil
            }
            return "\(script.language.rawValue) exited \(status): \(output)"
        case .timedOut:
            return "\(script.language.rawValue) timed out"
        case .failedToLaunch(let reason):
            return "\(script.language.rawValue) failed to launch: \(reason)"
        }
    }

    private static func modifiers(_ shortcut: KeymapShortcut) -> KeymapStepPerformer.Modifiers {
        var result: KeymapStepPerformer.Modifiers = []
        if shortcut.modifiers.contains(.command) { result.insert(.command) }
        if shortcut.modifiers.contains(.shift) { result.insert(.shift) }
        if shortcut.modifiers.contains(.option) { result.insert(.option) }
        if shortcut.modifiers.contains(.control) { result.insert(.control) }
        return result
    }
}
