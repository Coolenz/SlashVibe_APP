import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

/// Composition root for software update + remote device firmware distribution: manifest client, download/install/staging infrastructure,
/// the two orchestrators (SoftwareUpdateCoordinator / DeviceFirmwareRemoteUpdateFlow),
/// the badge store and the runtime lifecycle (UpdateRuntime is driven by RuntimeActivationGate;
/// no check timer starts while signed out / onboarding is incomplete).
enum SoftwareUpdateComposition {
    struct Result {
        let softwareUpdateCoordinator: SoftwareUpdateCoordinator
        let deviceFirmwareRemoteUpdateFlow: DeviceFirmwareRemoteUpdateFlow
        let badgeStore: UpdateBadgeStore
        let runtime: UpdateRuntime
    }

    @MainActor
    static func make(
        authenticatedSession: AuthenticatedURLSession,
        isVoiceBusy: @escaping @Sendable () async -> Bool,
        workflow: DeviceFirmwareWorkflowCoordinator,
        lightQueries: any DeviceLightMaintenanceSource,
        mergedFirmwareCatalog: MergedDeviceFirmwareCatalog,
        checkInterval: Duration = .seconds(24 * 60 * 60)
    ) -> Result {
        let manifestClient = UpdateManifestClient(
            endpoint: BackendEndpointConfiguration.User.updateCheckURL(
                from: BackendEndpointConfiguration.defaultUserOrigin),
            authenticatedSession: authenticatedSession)
        // Channel and backend origin are injected from the same source (Config/Environments/*.xcconfig → Info.plist),
        // not guessed separately by each of the Debug/Release build forms.
        let channel = UpdateChannelConfiguration.buildChannel
        let appVersion: @Sendable () -> String = {
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        }
        let registry = UpdateActivityRegistry(isVoiceBusy: isVoiceBusy)
        // The check path uses a lightweight maintenance query (does not tear down the address 1 session); the install workflow's presence check still goes through
        // ScreenFirmwareUpdateComposition's full maintenance-session implementation.
        let versionReadout = DeviceFirmwareVersionReadout(
            screenVersion: { try await lightQueries.queryRunningFirmwareVersion() },
            controllerUSB: { try await lightQueries.queryControllerUSBStatus() },
            micStatus: { target in try await lightQueries.queryMicFirmwareStatus(target: target) },
            cache: UserDefaultsDeviceFirmwareVersionCache())
        let software = SoftwareUpdateCoordinator(
            manifestSource: manifestClient,
            downloader: UpdatePackageDownloader(),
            installer: AppPackageInstaller(),
            registry: registry,
            stateStore: FileSoftwareUpdateStateStore(),
            appVersion: appVersion,
            macOSVersion: {
                let version = ProcessInfo.processInfo.operatingSystemVersion
                return SlashVibeDomain.AppVersion(
                    "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
            },
            currentAppURL: { Bundle.main.bundleURL },
            channel: channel,
            checkInterval: checkInterval,
            log: { SlashVibeLog.log($0, category: .update, level: $1) })

        let remote = DeviceFirmwareRemoteUpdateFlow(
            manifestSource: manifestClient,
            // Background timer arbitration reads only the local install record and does not disturb the device (TX/RX probing has a maintenance-window cost).
            recordedVersions: { await versionReadout.recordedVersions() },
            // The page check takes a three-end connection snapshot (versions actually read to calibrate the record), executed inside the flow's mutual exclusion.
            probeLive: { try await versionReadout.probeLive() },
            recordInstalledVersions: { targets in await versionReadout.recordInstalled(targets) },
            stager: RemoteDeviceFirmwareStager(),
            workflow: workflow,
            registry: registry,
            applyRemoteFiles: { files in
                guard let files else {
                    mergedFirmwareCatalog.clearRemote()
                    return
                }
                mergedFirmwareCatalog.installRemote(files)
            },
            appVersion: appVersion,
            channel: channel)

        let badgeStore = UpdateBadgeStore()
        badgeStore.attach(
            software: { await software.makeSnapshotStream() },
            remote: { await remote.makeSnapshotStream() },
            workflow: { await workflow.makeSnapshotStream() })
        let runtime = UpdateRuntime(
            software: software,
            remote: remote,
            badgeStore: badgeStore,
            checkInterval: checkInterval)
        return Result(
            softwareUpdateCoordinator: software,
            deviceFirmwareRemoteUpdateFlow: remote,
            badgeStore: badgeStore,
            runtime: runtime)
    }
}

/// UserDefaults persistence of the local install record: a single-key JSON. A corrupt record is treated as no record and cleared
/// (no record only means that end is considered in arrears and reminded once, not a fault surface).
private struct UserDefaultsDeviceFirmwareVersionCache: DeviceFirmwareVersionCacheStore {
    private let key = "device.firmware.versionRecord.v1"

    func load() -> DeviceFirmwareVersionRecord? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        do { return try JSONDecoder().decode(DeviceFirmwareVersionRecord.self, from: data) }
        catch {
            UserDefaults.standard.removeObject(forKey: key)
            return nil
        }
    }

    func store(_ record: DeviceFirmwareVersionRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
