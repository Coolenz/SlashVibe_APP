import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public enum DeviceFirmwareRemoteUpdateFlowError: Error, Sendable, Equatable, LocalizedError {
    /// refresh has not yet decided on an executable plan (or the plan is not update) and stageAndStart is called.
    case noApplicablePlan
    /// There is outstanding debt, but the targets owing it are all disconnected right now.
    case noConnectedTarget

    public var errorDescription: String? {
        switch self {
        case .noApplicablePlan: "No applicable remote firmware plan; refresh first."
        case .noConnectedTarget: "No firmware target that needs an update is connected."
        }
    }
}

/// Result of a live-read check triggered by the page; the connection snapshot and the verdict both live in DeviceFirmwareRemotePlanSnapshot.
/// When yielding, no state verdict is changed.
public enum DeviceFirmwareLiveCheckOutcome: Sendable, Equatable {
    case adjudicated
    /// Recording/transcription in progress: the device is not read, and the original verdict stays.
    case voiceDeferred
    /// Occupied by staged download, software update or another firmware operation: no check this round.
    case busyDeferred
}

/// Pre-flow for remote firmware distribution: manifest verdict (DeviceUpdatePlanner) → staged download (including the recheck in the
/// withdrawal window) → merge into the merged directory → trigger the existing OTA workflow and wait for it to wrap up.
/// Progress and results of the install segment are carried by DeviceFirmwareWorkflowSnapshot; this flow publishes only the pre-segment.
/// Mutual exclusion: stageAndStart holds .deviceFirmware throughout and releases it only when the workflow ends.
public actor DeviceFirmwareRemoteUpdateFlow {
    private let manifestSource: any UpdateManifestSource
    /// Version source for background verdicts: reads only the local install records and does not disturb the device.
    private let recordedVersions: @Sendable () async -> DeviceFirmwareReportedVersions
    /// Connection snapshot for the page check: three-target probing (including record calibration), which must run inside the .deviceFirmware exclusion;
    /// throws when another firmware operation occupies the device.
    private let probeLive: @Sendable () async throws -> DeviceFirmwareProbes
    private let recordInstalledVersions: @Sendable (DeviceUpdatePlannedTargets) async -> Void
    private let stager: any RemoteDeviceFirmwareStagingPort
    private let workflow: DeviceFirmwareWorkflowCoordinator
    private let registry: UpdateActivityRegistry
    private let applyRemoteFiles: @Sendable ([DeviceFirmwareTarget: StagedDeviceFirmwareFiles]?) -> Void
    private let appVersion: @Sendable () -> String
    private let channel: UpdateChannel

    private var current = DeviceFirmwareRemotePlanSnapshot()
    private var subscribers: [UUID: AsyncStream<DeviceFirmwareRemotePlanSnapshot>.Continuation] = [:]
    /// The complete outstanding-debt payload decided by refresh; stageAndStart takes a subset by the connection snapshot as the staging input.
    private var plannedTargets: DeviceUpdatePlannedTargets?
    /// The manifest most recently fetched successfully; reused when re-deciding from local records after install wraps up, with no extra network access.
    private var lastManifest: UpdateManifest?

    public init(
        manifestSource: any UpdateManifestSource,
        recordedVersions: @escaping @Sendable () async -> DeviceFirmwareReportedVersions,
        probeLive: @escaping @Sendable () async throws -> DeviceFirmwareProbes,
        recordInstalledVersions: @escaping @Sendable (DeviceUpdatePlannedTargets) async -> Void,
        stager: any RemoteDeviceFirmwareStagingPort,
        workflow: DeviceFirmwareWorkflowCoordinator,
        registry: UpdateActivityRegistry,
        applyRemoteFiles: @escaping @Sendable ([DeviceFirmwareTarget: StagedDeviceFirmwareFiles]?) -> Void,
        appVersion: @escaping @Sendable () -> String,
        channel: UpdateChannel
    ) {
        self.manifestSource = manifestSource
        self.recordedVersions = recordedVersions
        self.probeLive = probeLive
        self.recordInstalledVersions = recordInstalledVersions
        self.stager = stager
        self.workflow = workflow
        self.registry = registry
        self.applyRemoteFiles = applyRemoteFiles
        self.appVersion = appVersion
        self.channel = channel
    }

    // MARK: - Manifest verdict

    /// Background periodic verdict: manifest × local install records. Not logged in / offline → manifestUnavailable.
    /// Does not probe the device; the connection snapshot keeps the result of the last live read by the page.
    public func refresh() async {
        // No recheck is accepted while staging is in progress: refresh would overwrite the verdict state and tear apart the semantics of the in-flight download.
        guard current.status != .staging else { return }
        guard let manifest = await fetchManifest() else { return }
        adjudicate(manifest: manifest, reported: .none, recorded: await recordedVersions())
    }

    /// Page check entry: manifest first (offline does not disturb the device), then pass the voice exclusion to take the three-target connection snapshot.
    public func refreshLive() async -> DeviceFirmwareLiveCheckOutcome {
        guard current.status != .staging else { return .busyDeferred }
        guard let manifest = await fetchManifest() else { return .adjudicated }
        do {
            try await registry.begin(.deviceFirmware)
        } catch UpdateActivityConflictError.voiceBusy {
            return .voiceDeferred
        } catch {
            return .busyDeferred
        }
        let probes: DeviceFirmwareProbes
        do {
            probes = try await probeLive()
        } catch {
            await registry.end(.deviceFirmware)
            return .busyDeferred
        }
        await registry.end(.deviceFirmware)
        var value = current
        value.probes = probes
        commit(value)
        adjudicate(manifest: manifest, reported: probes.reported, recorded: await recordedVersions())
        return .adjudicated
    }

    private func fetchManifest() async -> UpdateManifest? {
        do {
            let manifest = try await manifestSource.fetchManifest(appVersion: appVersion(), channel: channel)
            lastManifest = manifest
            return manifest
        } catch {
            plannedTargets = nil
            commitStatus(.manifestUnavailable)
            return nil
        }
    }

    private func adjudicate(manifest: UpdateManifest,
                            reported: DeviceFirmwareReportedVersions,
                            recorded: DeviceFirmwareReportedVersions) {
        let plan = DeviceUpdatePlanner.plan(manifest: manifest, appVersion: appVersion(),
                                            reported: reported, recorded: recorded)
        switch plan {
        case .upToDate:
            plannedTargets = nil
            commitStatus(.upToDate)
        case .update(let setID, let targets):
            plannedTargets = targets
            var value = current
            value.status = .update(setID: setID, targets: targets.present)
            value.plan = targets
            commit(value)
        case .requiresAppUpdate(let minAppVersion):
            plannedTargets = nil
            commitStatus(.requiresAppUpdate(minAppVersion: minAppVersion))
        }
    }

    // MARK: - Staging + start

    /// Stage and install only targets that are "owing ∩ connected"; owing targets that are not connected stay in the records and the next reminder continues.
    public func stageAndStart() async throws {
        // .failed / .staged allow retrying with the same already-decided plan (the withdrawal window recheck is inside the downloader).
        guard let planned = plannedTargets, Self.canStage(from: current.status) else {
            throw DeviceFirmwareRemoteUpdateFlowError.noApplicablePlan
        }
        let connected = Self.connectedSubset(of: planned, probes: current.probes)
        guard !connected.isEmpty else { throw DeviceFirmwareRemoteUpdateFlowError.noConnectedTarget }
        try await registry.begin(.deviceFirmware)
        do {
            var value = current
            value.status = .staging
            value.stagedBytes = 0
            value.stagedTotalBytes = connected.totalPackageBytes
            commit(value)

            let files = try await stager.stage(
                targets: connected,
                manifestSource: manifestSource,
                appVersion: appVersion(),
                channel: channel,
                progress: { [weak self] bytes in
                    Task { await self?.receiveStagingProgress(bytes) }
                })

            applyRemoteFiles(files)
            var staged = current
            staged.status = .staged
            staged.stagedBytes = staged.stagedTotalBytes
            commit(staged)

            try await workflow.startBundledUpdate(downloadedBytes: files.mapValues(\.totalBytes))
            await waitForWorkflowCompletion()
            await registry.end(.deviceFirmware)
            // After the workflow wraps up, clear the remote slot: the next refresh decides again.
            applyRemoteFiles(nil)
            let outcome = await workflow.snapshot()
            if outcome.phase == .succeeded {
                // Write back only the targets actually installed this time; skipped (not connected) targets are not written back, and the debt is kept until the next reminder.
                let installed = Self.subset(of: connected, targets: outcome.completedTargets)
                if !installed.isEmpty { await recordInstalledVersions(installed) }
                // Re-decide from local records: if all are installed it lands in upToDate, and if some target was skipped it stays in update.
                if let manifest = lastManifest {
                    adjudicate(manifest: manifest, reported: .none, recorded: await recordedVersions())
                }
            }
        } catch {
            await registry.end(.deviceFirmware)
            applyRemoteFiles(nil)
            var value = current
            value.status = .failed(
                description: error.localizedDescription,
                retryable: Self.isRetryable(error))
            commit(value)
            throw error
        }
    }

    private static func canStage(from status: DeviceFirmwareRemotePlanStatus) -> Bool {
        switch status {
        case .update, .staged, .failed: true
        default: false
        }
    }

    private static func connectedSubset(of planned: DeviceUpdatePlannedTargets,
                                        probes: DeviceFirmwareProbes?) -> DeviceUpdatePlannedTargets {
        guard let probes else { return DeviceUpdatePlannedTargets(p4: nil, tx: nil, rx: nil) }
        return subset(of: planned, targets: planned.present.filter { probes.isConnected($0) })
    }

    private static func subset(of planned: DeviceUpdatePlannedTargets,
                               targets: [DeviceFirmwareTarget]) -> DeviceUpdatePlannedTargets {
        DeviceUpdatePlannedTargets(
            p4: targets.contains(.p4) ? planned.p4 : nil,
            tx: targets.contains(.tx) ? planned.tx : nil,
            rx: targets.contains(.rx) ? planned.rx : nil)
    }

    /// The workflow counts as holding the lock from preparing on; returning to a non-working snapshot wraps up.
    /// CancellationError passes straight through (the exclusion was already released by the caller's catch).
    private func waitForWorkflowCompletion() async {
        var seenWorking = false
        for await snapshot in await workflow.makeSnapshotStream() {
            if snapshot.isWorking {
                seenWorking = true
            } else if seenWorking {
                break
            }
        }
    }

    private func receiveStagingProgress(_ bytes: Int64) {
        guard current.status == .staging, bytes != current.stagedBytes else { return }
        var value = current
        value.stagedBytes = bytes
        commit(value)
    }

    private static func isRetryable(_ error: any Error) -> Bool {
        if let error = error as? UpdatePackageDownloadError {
            switch error {
            case .withdrawn, .checksumMismatch: return false
            case .serverRejected, .unexpectedResponse: return true
            }
        }
        // Other failures (the four manifest kinds / URLError, etc.) did not obtain a normal conclusion from the server, and are all rechecked:
        // a 4xx may also be a mid-deployment state where the gateway has a route but the service is not yet online, and a recheck recovers.
        return true
    }

    // MARK: - Snapshot

    public func snapshot() -> DeviceFirmwareRemotePlanSnapshot {
        current
    }

    public func makeSnapshotStream() -> AsyncStream<DeviceFirmwareRemotePlanSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }

    private func commitStatus(_ status: DeviceFirmwareRemotePlanStatus) {
        var value = current
        value.status = status
        // A non-.update verdict carries no plan payload; an explicit commit during staging keeps the plan for version display.
        if case .update = status {} else { value.plan = nil }
        commit(value)
    }

    private func commit(_ value: DeviceFirmwareRemotePlanSnapshot) {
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
