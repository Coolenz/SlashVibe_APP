import Foundation
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Reachability detectors for tests (design/mechanisms.md "Process probes"): the facts a test states, and no real process probe.
enum ReachabilityDetectorStubs {

    /// Claude's probe with fixed facts: the live `claude` processes, and whether the desktop app runs (as host pid 1000).
    static func claude(livePIDs: [Int32], guiRunning: Bool) -> ClaudeReachabilityDetector {
        ClaudeReachabilityDetector(
            processDetector: ClaudeProcessDetector(runExecutable: { _, _ in
                livePIDs.map(String.init).joined(separator: "\n")
            }),
            appRunning: MutableAppRunning(guiRunning)
        )
    }

    /// OpenCode's probe over real viewer records, with a fixed service fact.
    static func openCode(viewers: OpenCodeViewerRegistry, serviceRunning: Bool) -> OpenCodeReachabilityDetector {
        OpenCodeReachabilityDetector(
            viewers: viewers,
            serviceDetector: OpenCodeServiceDetector(runExecutable: { _, _ in serviceRunning ? "4242\n" : "" })
        )
    }
}
