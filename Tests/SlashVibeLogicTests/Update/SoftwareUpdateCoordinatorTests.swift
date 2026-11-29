import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

// MARK: - Test stubs

private actor StubManifestSource: UpdateManifestSource {
    var result: Result<UpdateManifest, any Error>
    private(set) var fetchCalls = 0

    init(result: Result<UpdateManifest, any Error> = .success(UpdateManifest(app: nil, deviceSets: []))) {
        self.result = result
    }

    func setResult(_ newValue: Result<UpdateManifest, any Error>) {
        result = newValue
    }

    func fetchManifest(appVersion: String, channel: UpdateChannel) async throws -> UpdateManifest {
        fetchCalls += 1
        switch result {
        case .success(let manifest): return manifest
        case .failure(let error): throw error
        }
    }
}

private actor StubDownloader: UpdatePackageDownloadPort {
    var stagedURL: URL
    var downloadCalls: [UpdatePackageReference] = []
    var removedSHA256: [String] = []
    private(set) var failure: (any Error)?

    init(stagedURL: URL, failure: (any Error)? = nil) {
        self.stagedURL = stagedURL
        self.failure = failure
    }

    func download(_ package: UpdatePackageReference,
                  manifestSource: any UpdateManifestSource,
                  appVersion: String, channel: UpdateChannel,
                  progress: (@Sendable (Int64) -> Void)?) async throws -> URL {
        downloadCalls.append(package)
        if let failure { throw failure }
        progress?(package.sizeBytes)
        return stagedURL
    }

    func removeStagedPackage(sha256: String) async throws {
        removedSHA256.append(sha256)
    }
}

private actor StubInstaller: AppPackageInstallPort {
    private var outcome: AppPackageInstallOutcome?
    private var failure: (any Error)?
    private(set) var installCalls: [URL] = []

    func setOutcome(_ outcome: AppPackageInstallOutcome?, failure: (any Error)?) {
        self.outcome = outcome
        self.failure = failure
    }

    func install(fromDMG dmgURL: URL, currentAppURL: URL) async throws -> AppPackageInstallOutcome {
        installCalls.append(dmgURL)
        if let failure { throw failure }
        return outcome ?? .installed(appURL: currentAppURL)
    }
}

private actor StubStateStore: SoftwareUpdateStateStore {
    var state: SoftwareUpdatePersistedState?
    private(set) var saved: [SoftwareUpdatePersistedState] = []

    func setState(_ state: SoftwareUpdatePersistedState?) { self.state = state }

    func load() async throws -> SoftwareUpdatePersistedState? { state }
    func save(_ state: SoftwareUpdatePersistedState) async throws {
        self.state = state
        saved.append(state)
    }
}

private final class VoiceBusyFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    var isBusy: Bool {
        lock.lock(); defer { lock.unlock() }
        return busy
    }
    func set(_ value: Bool) {
        lock.lock(); busy = value; lock.unlock()
    }
}

// MARK: - Suite

@Suite(.serialized)
struct SoftwareUpdateCoordinatorTests {
    private static let stagedURL = URL(fileURLWithPath: "/tmp/sv-update/staged-sha")

    private func appEntry(version: String, minMacOS: String? = nil) -> AppUpdateEntry {
        AppUpdateEntry(version: version, minMacOS: minMacOS,
                       url: URL(string: "https://download.slashvibe.ai/app/SlashVibe-\(version).dmg")!,
                       sha256: String(repeating: "a", count: 64), sizeBytes: 1_000,
                       notesZh: "n", notesEn: "n")
    }

    private func manifest(app: AppUpdateEntry?) -> UpdateManifest {
        UpdateManifest(app: app, deviceSets: [])
    }

    private func make(
        manifestResult: Result<UpdateManifest, any Error> = .success(.init(app: nil, deviceSets: [])),
        downloaderFailure: (any Error)? = nil,
        installerOutcome: AppPackageInstallOutcome? = nil,
        installerFailure: (any Error)? = nil,
        storedState: SoftwareUpdatePersistedState? = nil,
        voice: VoiceBusyFlag = VoiceBusyFlag(),
        appVersion: String = "0.3.6",
        macOS: AppVersion? = AppVersion("14.0")
    ) async -> (coordinator: SoftwareUpdateCoordinator, source: StubManifestSource,
          downloader: StubDownloader, installer: StubInstaller, store: StubStateStore,
          registry: UpdateActivityRegistry, voice: VoiceBusyFlag) {
        let source = StubManifestSource(result: manifestResult)
        let downloader = StubDownloader(stagedURL: Self.stagedURL, failure: downloaderFailure)
        let installer = StubInstaller()
        await installer.setOutcome(installerOutcome, failure: installerFailure)
        let store = StubStateStore()
        await store.setState(storedState)
        let registry = UpdateActivityRegistry(isVoiceBusy: { voice.isBusy })
        let coordinator = SoftwareUpdateCoordinator(
            manifestSource: source, downloader: downloader, installer: installer,
            registry: registry, stateStore: store,
            appVersion: { appVersion },
            macOSVersion: { macOS },
            currentAppURL: { URL(fileURLWithPath: "/Applications/SlashVibe.app") },
            channel: .prod)
        return (coordinator, source, downloader, installer, store, registry, voice)
    }

    // MARK: Check

    @Test
    func newerEntryBecomesAvailable() async throws {
        let entry = appEntry(version: "0.4.0")
        let made = await make(manifestResult: .success(manifest(app: entry)))
        await made.coordinator.check(manual: true)
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .available)
        #expect(snapshot.available?.version == "0.4.0")
        #expect(snapshot.currentVersion == "0.3.6")
        let latest = await made.coordinator.latestManifest()
        #expect(latest?.app?.version == "0.4.0")
    }

    @Test
    func sameOrOlderVersionIsUpToDate() async throws {
        for version in ["0.3.6", "0.3.5"] {
            let made = await make(manifestResult: .success(manifest(app: appEntry(version: version))))
            await made.coordinator.check(manual: true)
            let snapshot = await made.coordinator.snapshot()
            #expect(snapshot.phase == .upToDate, "\(version) should be up to date")
            #expect(snapshot.available == nil)
        }
    }

    @Test
    func macOSFloorBlocksEntry() async throws {
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0", minMacOS: "99.0.0"))))
        await made.coordinator.check(manual: true)
        #expect(await made.coordinator.snapshot().phase == .upToDate)
    }

    @Test
    func manualFailureSurfacesRetryableError() async throws {
        let made = await make(manifestResult: .failure(UpdateManifestError.offline))
        await made.coordinator.check(manual: true)
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .idle)
        #expect(snapshot.failure?.isRetryable == true)
    }

    /// Not logged in (the token provider error passes through as is): the automatic check silently skips; a manual check must have an outcome,
    /// giving a retryable failure rather than letting the button reset silently.
    @Test(arguments: [false, true])
    func notLoggedInIsSilentOnlyForAutomaticChecks(manual: Bool) async throws {
        let made = await make(manifestResult: .failure(NSError(domain: "MockAuthTokenProvider", code: 1)))
        await made.coordinator.check(manual: manual)
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .idle)
        #expect((snapshot.failure != nil) == manual)
        #expect(snapshot.failure?.isRetryable ?? true)
    }

    /// A manifest failure means no normal server conclusion was obtained, so it is always re-checkable: a 4xx may also be
    /// a deployment intermediate state of "gateway has the route, service not yet live"; re-checking after the service goes live recovers.
    @Test(arguments: [503, 500, 404, 403])
    func manifestServerRejectionsAreRetryable(statusCode: Int) async throws {
        let made = await make(manifestResult: .failure(UpdateManifestError.serverRejected(statusCode)))
        await made.coordinator.check(manual: true)
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .idle)
        #expect(snapshot.failure?.isRetryable == true)
        #expect(snapshot.failure?.description == UpdateManifestError.serverRejected(statusCode).errorDescription)
    }

    // MARK: Download

    @Test
    func downloadStagesPackageAndRecordsState() async throws {
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))))
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .readyToInstall)
        #expect(snapshot.stagedPackageURL == Self.stagedURL)
        #expect(snapshot.downloadedBytes == 1_000)
        let saved = await made.store.saved
        #expect(saved.last?.stagedAppDownload?.version == "0.4.0")
        #expect(await made.downloader.downloadCalls.count == 1)
    }

    @Test
    func downloadFailureKeepsOfferForRetry() async throws {
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))),
                        downloaderFailure: URLError(.timedOut))
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .idle)
        #expect(snapshot.available?.version == "0.4.0")
        #expect(snapshot.failure?.isRetryable == true)
    }

    @Test
    func downloadBlockedWhileDeviceFirmwareActive() async throws {
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))))
        try await made.registry.begin(.deviceFirmware)
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        #expect(await made.coordinator.snapshot().failure?.description.contains("deviceFirmware") == true)
        #expect(await made.downloader.downloadCalls.isEmpty)
        await made.registry.end(.deviceFirmware)
    }

    @Test
    func downloadBlockedWhileVoiceBusy() async throws {
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))))
        made.voice.set(true)
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        #expect(await made.coordinator.snapshot().failure != nil)
        #expect(await made.downloader.downloadCalls.isEmpty)
    }

    /// Version withdrawn: a retry would only get the same result, so the failure must be marked non-retryable.
    @Test
    func withdrawnDownloadIsNotRetryable() async throws {
        let packageURL = URL(string: "https://download.slashvibe.ai/app/SlashVibe-0.4.0.dmg")!
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))),
                        downloaderFailure: UpdatePackageDownloadError.withdrawn(url: packageURL))
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .idle)
        #expect(snapshot.failure?.isRetryable == false)
    }

    /// Package verification mismatch (downloaded content differs from the manifest SHA256): likewise non-retryable.
    @Test
    func checksumMismatchDownloadIsNotRetryable() async throws {
        let packageURL = URL(string: "https://download.slashvibe.ai/app/SlashVibe-0.4.0.dmg")!
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))),
                        downloaderFailure: UpdatePackageDownloadError.checksumMismatch(
                            expected: String(repeating: "a", count: 64),
                            actual: String(repeating: "b", count: 64), url: packageURL))
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .idle)
        #expect(snapshot.failure?.isRetryable == false)
    }

    // MARK: Install

    @Test
    func installSuccessClearsStagingRecord() async throws {
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))),
                        installerOutcome: .installed(appURL: URL(fileURLWithPath: "/Applications/SlashVibe.app")))
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        let outcome = await made.coordinator.installNow()
        #expect(outcome == .installed(appURL: URL(fileURLWithPath: "/Applications/SlashVibe.app")))
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .installed)
        #expect(snapshot.stagedPackageURL == nil)
        let saved = await made.store.saved
        #expect(saved.last?.stagedAppDownload == nil)
        #expect(await made.downloader.removedSHA256 == [String(repeating: "a", count: 64)])
    }

    @Test
    func installVerificationFailureKeepsStagedFile() async throws {
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))),
                        installerFailure: AppPackageInstallError.verificationFailed("team mismatch"))
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        let outcome = await made.coordinator.installNow()
        #expect(outcome == nil)
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.phase == .idle)
        #expect(snapshot.failure?.isRetryable == false)
        #expect(snapshot.stagedPackageURL == Self.stagedURL)
        #expect(await made.downloader.removedSHA256.isEmpty)
    }

    @Test(arguments: [
        AppPackageInstallError.dmgMountFailed("hdiutil exit 1: image not recognized"),
        AppPackageInstallError.verificationFailed("TeamID mismatch: expected ABC1234567"),
        AppPackageInstallError.installFailed("copy from mount failed: disk full")
    ])
    func installationFailurePreservesSpecificReason(error: AppPackageInstallError) async throws {
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))),
                              installerFailure: error)
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        #expect(await made.coordinator.installNow() == nil)
        let snapshot = await made.coordinator.snapshot()
        let expected: String
        switch error {
        case .dmgMountFailed(let detail), .verificationFailed(let detail), .installFailed(let detail):
            expected = detail
        case .appNotFound:
            Issue.record("Expected an installation failure with detail")
            return
        }
        #expect(snapshot.failure?.description == expected)
        #expect(snapshot.failure?.isRetryable == false)
        #expect(snapshot.stagedPackageURL == Self.stagedURL)
        #expect(await made.downloader.removedSHA256.isEmpty)
        #expect(await made.registry.activeKinds().isEmpty)
    }

    @Test
    func missingApplicationFailureIdentifiesPackageLocation() async throws {
        let mountPoint = URL(fileURLWithPath: "/tmp/sv-update/empty-volume")
        let made = await make(manifestResult: .success(manifest(app: appEntry(version: "0.4.0"))),
                              installerFailure: AppPackageInstallError.appNotFound(mountPoint: mountPoint))
        await made.coordinator.check(manual: true)
        await made.coordinator.startDownload()
        #expect(await made.coordinator.installNow() == nil)
        let snapshot = await made.coordinator.snapshot()
        #expect(snapshot.failure?.description ==
            "No application was found in the update package at \(mountPoint.path).")
        #expect(snapshot.failure?.isRetryable == false)
    }

    // MARK: Restart verification

    @Test
    func launchVerificationRemovesInstalledStaging() async throws {
        let made = await make(storedState: SoftwareUpdatePersistedState(
            stagedAppDownload: .init(version: "0.3.6", sha256: String(repeating: "a", count: 64))))
        await made.coordinator.start()
        #expect(await made.downloader.removedSHA256 == [String(repeating: "a", count: 64)])
        let saved = await made.store.saved
        #expect(saved.last?.stagedAppDownload == nil)
        await made.coordinator.stop()
    }

}
