#if DEBUG
import Foundation
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

/// Debug input: with `SLASHVIBE_DEBUG_DEVICE_INPUT=stdin`, the process's standard input carries the device's debug keys — one
/// `ScreenInputEventKind` name a line, such as `switchBoardNext`, `rotateNext` or `pressPrimary` — and every line is sent to the current
/// device endpoint as the debug keys are (`ActiveDeviceEndpoint.sendInputCommand`). The end-to-end run launches the packaged app this way
/// to press the simulated device's keys without taking the keyboard focus; a launch without the variable reads nothing.
/// Nobody is at the window of such a launch: it opens no home window and does not activate the app (`HomeAutoOpener`), and the
/// simulated device's screen keeps running while its window is covered or on another desktop (`DeviceWindowScreen`) — the
/// firmware runs only while frames are rendered.
@MainActor
enum DebugDeviceInputComposition {
    static let environmentKey = "SLASHVIBE_DEBUG_DEVICE_INPUT"

    /// Whether this launch takes the debug keys from standard input.
    static let isEnabled = ProcessInfo.processInfo.environment[environmentKey] == "stdin"

    static func startIfEnabled(endpoint: ActiveDeviceEndpoint) {
        guard isEnabled else { return }
        let (lines, continuation) = AsyncStream<String>.makeStream()
        // Standard input blocks until a line arrives: it gets a thread of its own, and none of the cooperative ones.
        Thread.detachNewThread {
            while let line = readLine() { continuation.yield(line) }
            continuation.finish()
        }
        Task { @MainActor in
            for await line in lines {
                await send(line) { try await endpoint.sendInputCommand($0) }
            }
        }
    }

    /// Sends the debug key one line names. An empty line is nothing; a name that is no debug key is reported and skipped.
    static func send(_ line: String, deliver: @MainActor (ScreenInputEventKind) async throws -> Void) async {
        let name = line.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        guard let kind = ScreenInputEventKind(rawValue: name) else {
            SlashVibeLog.log(
                "debug device input: \"\(name)\" is not a device debug key", category: .display, level: .warning)
            return
        }
        do {
            try await deliver(kind)
        } catch {
            SlashVibeLog.log(
                "debug device input: \(name) was not sent: \(error)", category: .display, level: .warning)
        }
    }
}
#endif
