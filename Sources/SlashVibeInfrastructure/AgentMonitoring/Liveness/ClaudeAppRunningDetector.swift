import AppKit
import Foundation
import SlashVibeDomain

/// Claude implementation of `AgentAppRunStateSource`: checks whether the Claude desktop app
/// (`com.anthropic.claudefordesktop`, 3p build — verified) is running (GUI-open
/// signal), and provides the host process identity `(pid, launchTime)` for probe binding.
///
/// GUI open → all unarchived sessions in the Code list are reachable (aligned with Codex GUI semantics). Isomorphic to
/// `CodexAppRunningDetector`, differing only in bundle id; if the release bundle id
/// differs, inject it through `bundleIdentifier`.
public struct ClaudeAppRunningDetector: AgentAppRunStateSource {

    private let bundleIdentifier: String

    public init(bundleIdentifier: String = "com.anthropic.claudefordesktop") {
        self.bundleIdentifier = bundleIdentifier
    }

    public func isRunning() async -> Bool {
        !Self.runningApplications(bundleIdentifier: bundleIdentifier).isEmpty
    }

    /// Identity of the currently running Claude desktop app instance. `launchTime` distinguishes instances: reopening after a force kill
    /// is always a new instance (new pid + new launchTime), and PID reuse is also resolved by launchTime; an identity
    /// change triggers rebinding and the zombie-turn check (design/perception.md "Zombie-turn check"). `NSRunningApplication` does not expose the launch time directly, so use
    /// `ProcessStartTime` to get it (one syscall).
    public func runningHostProcess() async -> AgentHostProcess? {
        guard let app = Self.runningApplications(bundleIdentifier: bundleIdentifier).first else {
            return nil
        }
        return AgentHostProcess(
            pid: app.processIdentifier,
            launchTime: ProcessStartTime.forPID(app.processIdentifier)
        )
    }

    /// Synchronous judgment (for the ingress admission gate): the `NSRunningApplication` query is inherently synchronous,
    /// while the protocol method is async, so it cannot go directly into a `@Sendable () -> Bool` gate closure.
    public func isRunningNow() -> Bool {
        !Self.runningApplications(bundleIdentifier: bundleIdentifier).isEmpty
    }

    private static func runningApplications(bundleIdentifier: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    }
}
