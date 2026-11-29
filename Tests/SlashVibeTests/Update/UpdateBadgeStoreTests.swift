import Combine
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp

/// Publishing discipline of the badge store: this store is forwarded globally via AppServices, and byte-progress ticks of download/staging
/// must not trigger objectWillChange; only changes in display semantics (phase / version / firmware verdict / badge attribution) publish.
@Suite
@MainActor
struct UpdateBadgeStoreTests {

    /// The reminder candidate appears as "a new version just became available" and carries the app update highlights; after user intervention the phase withdraws the candidate.
    @Test
    func noticeFollowsAvailablePhaseAndCarriesNotes() async throws {
        let (softwareStream, software) = Self.makeStream(of: SoftwareUpdateSnapshot.self)
        let (remoteStream, _) = Self.makeStream(of: DeviceFirmwareRemotePlanSnapshot.self)
        let (workflowStream, _) = Self.makeStream(of: DeviceFirmwareWorkflowSnapshot.self)
        let store = UpdateBadgeStore()
        store.attach(
            software: { softwareStream },
            remote: { remoteStream },
            workflow: { workflowStream })
        store.setServicesActive(true)

        var snapshot = SoftwareUpdateSnapshot()
        snapshot.phase = .available
        snapshot.currentVersion = "0.3.16"
        snapshot.available = AppUpdateEntry(version: "0.3.17", minMacOS: nil,
            url: URL(string: "https://example.com/sv.dmg")!, sha256: String(repeating: "0", count: 64),
            sizeBytes: 1, notesZh: "\u{4FEE}\u{590D}\u{4E0E}\u{6539}\u{8FDB}", notesEn: "Fixes and improvements") // Chinese release notes: "Fixes and improvements"
        software.yield(snapshot)
        try await Self.eventually { store.notice != nil }
        #expect(store.notice?.kind == .app)
        #expect(store.notice?.identity == "app:0.3.17")
        #expect(store.notice?.versionText == "0.3.17")
        #expect(store.notice?.noteTextZh == "\u{4FEE}\u{590D}\u{4E0E}\u{6539}\u{8FDB}")
        #expect(store.notice?.noteTextEn == "Fixes and improvements")

        snapshot.phase = .downloading
        software.yield(snapshot)
        try await Self.eventually { store.notice == nil }
    }

    private static func makeStream<T>(
        of type: T.Type = T.self
    ) -> (AsyncStream<T>, AsyncStream<T>.Continuation) {
        var continuation: AsyncStream<T>.Continuation!
        let stream = AsyncStream<T> { continuation = $0 }
        return (stream, continuation)
    }

    private static func eventually(
        timeout: TimeInterval = 2,
        pollInterval: TimeInterval = 0.01,
        condition: @escaping () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return
            }
            try await Task.sleep(for: .seconds(pollInterval))
        }
        Issue.record("Condition not met before timeout")
    }
}
