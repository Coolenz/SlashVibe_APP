import Foundation
import Testing
@testable import SlashVibeInfrastructure

/// `ProcessToolRunner` (design/mechanisms.md "Process probes"): the stdout of one probe tool, and no answer when the tool fails.
@Suite struct ProcessToolRunnerTests {

    @Test
    func stdoutIsReturned() {
        #expect(ProcessToolRunner.run(URL(fileURLWithPath: "/bin/echo"), ["probe"]) == "probe\n")
    }

    @Test
    func noMatchStatusStillReturnsTheOutput() {
        // `pgrep` and `lsof` exit with 1 when nothing matches: that is an answer, not a failure.
        #expect(ProcessToolRunner.run(URL(fileURLWithPath: "/usr/bin/false"), []) == "")
    }

    @Test
    func anotherExitStatusIsNoAnswer() {
        #expect(ProcessToolRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "exit 2"]) == nil)
    }

    @Test
    func missingToolIsNoAnswer() {
        #expect(ProcessToolRunner.run(
            URL(fileURLWithPath: "/nonexistent/pgrep"), ["-x", "claude"]) == nil)
    }
}
