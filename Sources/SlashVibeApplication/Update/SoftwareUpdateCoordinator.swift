import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Runtime source of truth for software update: orchestration of checking (startup + timer + manual), downloading and installing, and snapshot publishing.
/// A check also exposes the latest manifest to the device firmware flow (deviceSets are consumed by DeviceUpdatePlanner);
/// this coordinator only arbitrates the App entry (strict update + minMacOS gate).
/// Update prompts are presented by the UI (badge / sidebar reminder bubble, phase == .available); the coordinator itself
/// holds no persistent prompt facts, and the bubble's per-version ignore memory belongs to view-layer preferences.
/// Restart verification: the version and SHA256 are recorded when the download completes; at startup, if the running version >= the recorded version, the staging is cleared.
public actor SoftwareUpdateCoordinator: SoftwareUpdatePort {
    private let manifestSource: any UpdateManifestSource
    private let downloader: any UpdatePackageDownloadPort
    private let installer: any AppPackageInstallPort
    private let registry: UpdateActivityRegistry
    private let stateStore: any SoftwareUpdateStateStore
    private let appVersionText: @Sendable () -> String
    private let macOSVersion: @Sendable () -> AppVersion?
    private let currentAppURL: @Sendable () -> URL
    private let channel: UpdateChannel
    private let checkInterval: Duration
    // The Application layer must not import Infrastructure (SlashVibeLog lives there); logging is injected through a closure.
    private let log: @Sendable (String, LogLevel) -> Void

    private var current = SoftwareUpdateSnapshot()
    private var subscribers: [UUID: AsyncStream<SoftwareUpdateSnapshot>.Continuation] = [:]
    private var latestManifestValue: UpdateManifest?
    private var persisted = SoftwareUpdatePersistedState()
    private var scheduledTask: Task<Void, Never>?

    public init(
        manifestSource: any UpdateManifestSource,
        downloader: any UpdatePackageDownloadPort,
        installer: any AppPackageInstallPort,
        registry: UpdateActivityRegistry,
        stateStore: any SoftwareUpdateStateStore,
        appVersion: @escaping @Sendable () -> String,
        macOSVersion: @escaping @Sendable () -> AppVersion?,
        currentAppURL: @escaping @Sendable () -> URL,
        channel: UpdateChannel,
        checkInterval: Duration = .seconds(24 * 60 * 60),
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.manifestSource = manifestSource
        self.downloader = downloader
        self.installer = installer
        self.registry = registry
        self.stateStore = stateStore
        self.appVersionText = appVersion
        self.macOSVersion = macOSVersion
        self.currentAppURL = currentAppURL
        self.channel = channel
        self.checkInterval = checkInterval
        self.log = log
    }

    // MARK: - Lifecycle

    /// Startup sequence: read persistent state -> restart version verification clears staging -> first check -> timer loop.
    /// A failure to read persistent state does not block startup (no record is treated as a first install).
    public func start() async {
        if let stored = try? await stateStore.load() {
            persisted = stored
        }
        current.currentVersion = appVersionText()
        await verifyStagingOnLaunch()
        await check(manual: false)
        let interval = checkInterval
        scheduledTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                await self?.scheduledCheck()
            }
        }
    }

    public func stop() {
        scheduledTask?.cancel()
        scheduledTask = nil
    }

    // MARK: - Checking

    /// manual == true: the user checks explicitly and a failure must surface; false: timer/startup check, a failure is silent and keeps the existing state.
    /// Always skipped during installing / installed (not yet restarted): a new-version prompt overriding an install that has not taken effect would mislead
    /// (restart verification is first in start() on the next launch; after restart normal checking resumes automatically).
    /// Returns the snapshot after the check settles: callers (such as the About section's summary row) use it to decide whether to bring up the update dialog.
    @discardableResult
    public func check(manual: Bool) async -> SoftwareUpdateSnapshot {
        guard !current.isBusy, current.phase != .installed else { return current }
        current.currentVersion = appVersionText()
        log("update check start manual=\(manual) current=\(current.currentVersion) channel=\(channel.rawValue)", .info)
        var value = current
        value.phase = .checking
        value.failure = nil
        commit(value)

        let manifest: UpdateManifest
        do {
            manifest = try await manifestSource.fetchManifest(appVersion: current.currentVersion, channel: channel)
        } catch is CancellationError {
            return current
        } catch let error as UpdateManifestError {
            log("update check failed: \(error)", .warning)
            if manual {
                var failed = current
                failed.phase = .idle
                failed.failure = .init(
                    description: error.localizedDescription,
                    // A manifest failure means no normal conclusion was obtained from the server, so it is always rechecked:
                    // a 4xx may also be an intermediate deployment state where the gateway has a route but the service is not yet live.
                    isRetryable: true)
                commit(failed)
            } else {
                var value = current
                value.phase = restorePhaseAfterSilentFailure()
                commit(value)
            }
            return current
        } catch {
            // Auth-class failures such as not signed in (token provider errors pass through unchanged): automatic checks are skipped silently;
            // a manual check needs a conclusion, and the button must not reset silently.
            log("update check skipped (credential/auth): \(error)", .warning)
            var value = current
            if manual {
                value.phase = .idle
                value.failure = .init(description: String(describing: error), isRetryable: true)
            } else {
                value.phase = restorePhaseAfterSilentFailure()
            }
            commit(value)
            return current
        }

        latestManifestValue = manifest
        var resolved = current
        switch Self.resolve(manifest.app, currentVersion: current.currentVersion, macOS: macOSVersion()) {
        case .available(let entry):
            resolved.available = entry
            resolved.phase = .available
            log("update available \(entry.version) (current \(resolved.currentVersion))", .info)
        case .upToDate(let reason):
            resolved.available = nil
            resolved.stagedPackageURL = nil
            resolved.phase = .upToDate
            log("no update: \(reason)", .info)
        }
        resolved.failure = nil
        commit(resolved)
        return resolved
    }

    public func latestManifest() -> UpdateManifest? {
        latestManifestValue
    }

    // MARK: - Download and install

    public func startDownload() async {
        // .idle + available is allowed (the retry path after a failed download).
        guard let entry = current.available,
              current.phase == .available || current.phase == .idle else { return }
        do {
            try await registry.begin(.softwareUpdate)
        } catch {
            var value = current
            value.phase = .idle
            value.failure = .init(description: error.localizedDescription, isRetryable: true)
            commit(value)
            return
        }
        // Mutual exclusion is held for the whole download; the install requests it separately (avoids holding the lock for a long idle period).
        var value = current
        value.phase = .downloading
        value.downloadedBytes = 0
        value.totalBytes = entry.package.sizeBytes
        value.failure = nil
        commit(value)

        do {
            let url = try await downloader.download(
                entry.package,
                manifestSource: manifestSource,
                appVersion: current.currentVersion,
                channel: channel,
                progress: { [weak self] bytes in
                    Task { await self?.receiveDownloadProgress(bytes) }
                })
            await registry.end(.softwareUpdate)
            persisted.stagedAppDownload = .init(version: entry.version, sha256: entry.package.sha256)
            try? await stateStore.save(persisted)
            var done = current
            done.phase = .readyToInstall
            done.stagedPackageURL = url
            done.downloadedBytes = entry.package.sizeBytes
            done.failure = nil
            commit(done)
        } catch is CancellationError {
            await registry.end(.softwareUpdate)
            var value = current
            value.phase = .available
            value.failure = nil
            commit(value)
        } catch {
            await registry.end(.softwareUpdate)
            var value = current
            value.phase = .idle
            value.failure = .init(
                description: error.localizedDescription,
                isRetryable: Self.isRetryableDownload(error))
            commit(value)
        }
    }

    /// Installs and returns the result; once replacement succeeds or the file is copied to the manual drag location, the staging record is cleared.
    public func installNow() async -> AppPackageInstallOutcome? {
        guard current.phase == .readyToInstall, let dmgURL = current.stagedPackageURL else { return nil }
        do {
            try await registry.begin(.softwareUpdate)
        } catch {
            var value = current
            value.failure = .init(description: error.localizedDescription, isRetryable: true)
            commit(value)
            return nil
        }
        var value = current
        value.phase = .installing
        value.failure = nil
        commit(value)

        let outcome: AppPackageInstallOutcome
        let stagedSHA = persisted.stagedAppDownload?.sha256
        do {
            outcome = try await installer.install(fromDMG: dmgURL, currentAppURL: currentAppURL())
        } catch {
            await registry.end(.softwareUpdate)
            log("install failed: \(error)", .error)
            var failed = current
            failed.phase = .idle
            failed.failure = .init(description: Self.installFailureDescription(error), isRetryable: false)
            commit(failed)
            return nil
        }
        await registry.end(.softwareUpdate)

        persisted.stagedAppDownload = nil
        try? await stateStore.save(persisted)
        if let stagedSHA {
            try? await downloader.removeStagedPackage(sha256: stagedSHA)
        }
        var done = current
        done.phase = .installed
        done.stagedPackageURL = nil
        done.failure = nil
        if case .manualDragRequired(let appURL) = outcome {
            done.manualDragAppURL = appURL
        }
        commit(done)
        return outcome
    }

    private func receiveDownloadProgress(_ bytes: Int64) {
        guard current.phase == .downloading, bytes != current.downloadedBytes else { return }
        var value = current
        value.downloadedBytes = bytes
        commit(value)
    }

    /// Running version >= downloaded record version = the install has taken effect (or the user installed the newer version manually), clear staging;
    /// if version parsing fails on either side, treat it as unverified and keep staging for a manual reinstall.
    private func verifyStagingOnLaunch() async {
        guard let staged = persisted.stagedAppDownload,
              let running = AppVersion(appVersionText()),
              let recorded = AppVersion(staged.version),
              running >= recorded else { return }
        try? await downloader.removeStagedPackage(sha256: staged.sha256)
        persisted.stagedAppDownload = nil
        try? await stateStore.save(persisted)
    }

    private func scheduledCheck() async {
        guard !current.isBusy else { return }
        await check(manual: false)
    }

    /// The phase to fall back to after a silent failure: if there was a pending update, return to available, otherwise idle.
    private func restorePhaseAfterSilentFailure() -> SoftwareUpdatePhase {
        current.available != nil ? .available : .idle
    }

    private static func installFailureDescription(_ error: any Error) -> String {
        guard let error = error as? AppPackageInstallError else {
            return error.localizedDescription
        }
        switch error {
        case .dmgMountFailed(let detail), .verificationFailed(let detail), .installFailed(let detail):
            return detail
        case .appNotFound(let mountPoint):
            return "No application was found in the update package at \(mountPoint.path)."
        }
    }

    private static func isRetryableDownload(_ error: any Error) -> Bool {
        if let error = error as? UpdatePackageDownloadError {
            switch error {
            case .withdrawn, .checksumMismatch: return false
            case .serverRejected, .unexpectedResponse: return true
            }
        }
        return error is URLError || error is CancellationError
    }

    private enum AppEntryResolution {
        case available(AppUpdateEntry)
        case upToDate(String)
    }

    private static func resolve(_ entry: AppUpdateEntry?,
                                currentVersion: String,
                                macOS running: AppVersion?) -> AppEntryResolution {
        guard let entry else { return .upToDate("manifest has no app entry") }
        if let reason = rejectionReason(entry, currentVersion: currentVersion, macOS: running) {
            return .upToDate(reason)
        }
        return .available(entry)
    }

    /// Reason the entry does not apply; nil = applies. A missing gate = no restriction; a gate that fails to parse = the entry is treated as not applicable
    /// (better to miss a prompt than to blindly allow).
    private static func rejectionReason(_ entry: AppUpdateEntry,
                                        currentVersion: String,
                                        macOS running: AppVersion?) -> String? {
        guard let current = AppVersion(currentVersion) else { return "current version unparseable: \(currentVersion)" }
        guard let candidate = AppVersion(entry.version) else { return "entry version unparseable: \(entry.version)" }
        guard candidate > current else { return "entry \(entry.version) not newer than current \(currentVersion)" }
        // An empty gate is equivalent to a missing one = no restriction: the server serializes "no gate" as "" rather than omitting the key
        // (slashvibe_server apps/user-api/internal/config/update.go MinMacOS "empty = no restriction").
        guard let floorText = entry.minMacOS, !floorText.isEmpty else { return nil }
        guard let floor = AppVersion(floorText) else { return "minMacOS unparseable: \(floorText)" }
        guard let running else { return "running macOS version unknown, minMacOS \(floorText) required" }
        if running < floor { return "macOS \(running) below minMacOS \(floorText)" }
        return nil
    }

    // MARK: - Snapshot

    public func snapshot() -> SoftwareUpdateSnapshot {
        current
    }

    public func makeSnapshotStream() -> AsyncStream<SoftwareUpdateSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }

    private func commit(_ value: SoftwareUpdateSnapshot) {
        guard current != value else { return }
        current = value
        for subscriber in subscribers.values {
            subscriber.yield(value)
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }
}
