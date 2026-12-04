import AppKit
import Foundation
import SlashVibeDomain

/// Codex implementation of `AgentAppRunStateSource`: checks whether Codex.app (`com.openai.codex`)
/// is running (GUI-open signal), and provides the host process identity `(pid, launchTime)` for probe
/// binding.
///
/// Scan scope follows the agent program's run state: GUI open → all unarchived sessions are visible (idle baseline, the GUI takes precedence and
/// the CLI is ignored). Uses `NSRunningApplication` to look up the bundle id, independent of which fds
/// app-server holds (lsof is no longer used to judge the GUI).
public struct CodexAppRunningDetector: AgentAppRunStateSource {

    private let bundleIdentifier: String

    public init(bundleIdentifier: String = "com.openai.codex") {
        self.bundleIdentifier = bundleIdentifier
    }

    public func isRunning() async -> Bool {
        !NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier
        ).isEmpty
    }

    /// Identity of the currently running Codex.app instance. `launchTime` distinguishes instances: reopening after a force kill is always a
    /// new instance (new pid + new launchTime), and PID reuse is also resolved by launchTime; an identity change
    /// triggers rebinding and the zombie-turn check (design/perception.md "Zombie-turn check").
    /// `NSRunningApplication` does not expose the launch time directly, so use `ProcessStartTime` to get it (one syscall).
    public func runningHostProcess() async -> AgentHostProcess? {
        guard let app = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier).first
        else {
            return nil
        }
        return AgentHostProcess(
            pid: app.processIdentifier,
            launchTime: ProcessStartTime.forPID(app.processIdentifier)
        )
    }
}
