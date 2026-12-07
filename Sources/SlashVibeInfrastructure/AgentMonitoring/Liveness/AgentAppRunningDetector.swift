import AppKit
import Foundation
import SlashVibeDomain

/// An agent desktop app as `AgentAppRunStateSource`: whether an app with the bundle id is running (the GUI-open signal), and the
/// host process identity `(pid, launchTime)` for probe binding. One instance per agent, built with that agent's bundle id.
public struct AgentAppRunningDetector: AgentAppRunStateSource {

    /// Claude Desktop, the third-party-subscription build (verified).
    public static let claudeDesktopBundleIdentifier = "com.anthropic.claudefordesktop"

    /// Codex.app.
    public static let codexBundleIdentifier = "com.openai.codex"

    private let bundleIdentifier: String

    public init(bundleIdentifier: String) {
        self.bundleIdentifier = bundleIdentifier
    }

    public func isRunning() async -> Bool {
        runningApplication() != nil
    }

    /// Identity of the running instance. `launchTime` distinguishes instances: reopening after a force kill
    /// is always a new instance (new pid + new launchTime), and PID reuse is also resolved by launchTime; an identity
    /// change triggers rebinding and the zombie-turn check (design/perception.md "Zombie-turn check"). `NSRunningApplication` does not expose the launch time directly, so use
    /// `ProcessStartTime` to get it (one syscall).
    public func runningHostProcess() async -> AgentHostProcess? {
        guard let app = runningApplication() else {
            return nil
        }
        return AgentHostProcess(
            pid: app.processIdentifier,
            launchTime: ProcessStartTime.forPID(app.processIdentifier)
        )
    }

    private func runningApplication() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first
    }
}
