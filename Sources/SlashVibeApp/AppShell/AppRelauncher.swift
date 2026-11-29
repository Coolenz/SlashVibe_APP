import AppKit
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

/// Relaunch the app as a new instance (screen-recording authorization does not take effect live; a restart after authorization captures real frames).
///
/// First spawn an `open -n` that waits for the old PID to exit, then take the normal quit path: once the old process exits and releases the singleton lock,
/// the new instance can acquire runtime ownership. The spawned process is taken over by launchd after the parent exits and is unaffected.
@MainActor
enum AppRelauncher {
    static func relaunchAndQuit(shell: ApplicationShell) {
        let bundlePath = Bundle.main.bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "while /bin/kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; shift; /usr/bin/open -n \"$@\"",
            "slashvibe-relaunch", String(ProcessInfo.processInfo.processIdentifier), bundlePath,
        ]
        #if DEBUG
        process.arguments?.append(contentsOf: DebugUIHotReload.relaunchArguments)
        #endif
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            SlashVibeLog.log(
                "relaunch spawn failed: \(error.localizedDescription)",
                category: .ui,
                level: .error
            )
            return
        }
        shell.quit()
    }
}
