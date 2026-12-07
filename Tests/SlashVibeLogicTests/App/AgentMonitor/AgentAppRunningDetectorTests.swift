import Foundation
import Testing
@testable import SlashVibeInfrastructure

/// `AgentAppRunningDetector`: whether an agent desktop app runs, found by its bundle id.
@Suite struct AgentAppRunningDetectorTests {

    @Test
    func bundleIdNoAppRunsUnderReportsNotRunning() async {
        let detector = AgentAppRunningDetector(bundleIdentifier: "com.slashvibe.no.such.app")

        #expect(await detector.isRunning() == false)
        #expect(await detector.runningHostProcess() == nil)
    }
}
