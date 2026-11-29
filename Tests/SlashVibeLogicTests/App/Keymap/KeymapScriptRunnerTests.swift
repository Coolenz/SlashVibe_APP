import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite
struct KeymapScriptRunnerTests {
    @Test
    func shellOutputAndExitStatusAreReported() async {
        #expect(await KeymapScriptRunner.run("echo hello", language: .shell) == .finished(status: 0, output: "hello\n"))
        #expect(await KeymapScriptRunner.run("echo oops >&2; exit 3", language: .shell) == .finished(status: 3, output: "oops\n"))
    }

    @Test
    func longRunningScriptIsStoppedAtTheTimeout() async {
        #expect(await KeymapScriptRunner.run("sleep 5", language: .shell, timeout: .milliseconds(300)) == .timedOut)
    }

    @Test
    func javascriptRunsThroughOsascript() async {
        #expect(await KeymapScriptRunner.run("1 + 2", language: .javascript) == .finished(status: 0, output: "3\n"))
    }
}
