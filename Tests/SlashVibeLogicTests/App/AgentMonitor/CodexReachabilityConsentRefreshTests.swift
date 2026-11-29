import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

@Suite struct CodexReachabilityConsentRefreshTests {
    @Test func explicitRefreshDoesNotReuseProcessMemoAfterReenable() async {
        let host = ConsentHostState()
        let detector = CodexReachabilityDetector(
            detector: CodexCLIWindowDetector(runShell: { _, _ in "" }),
            appRunning: host,
            sessionRootURL: URL(fileURLWithPath: "/tmp/codex-consent-fixture"),
            clock: { Date(timeIntervalSince1970: 1800000000) }
        )
        #expect(await detector.snapshot().guiHost?.pid == 42)
        await host.stop()
        #expect(await detector.snapshot().guiHost?.pid == 42)
        #expect(await detector.snapshot(forceRefresh: true).guiHost == nil)
        #expect(await detector.snapshot().guiHost == nil)
    }
}

actor ConsentHostState: AgentAppRunStateSource {
    private var running = true
    func stop() { running = false }
    func isRunning() async -> Bool { running }
    func runningHostProcess() async -> AgentHostProcess? {
        running ? .init(pid: 42, launchTime: nil) : nil
    }
}
