import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import SlashVibeDeviceClient

enum ScreenFirmwareUpdateComposition {
    struct Result {
        let hallCoordinator: WirelessHallCalibrationCoordinator
        let initializationCoordinator: DeviceInitializationCoordinator
        let workflowCoordinator: DeviceFirmwareWorkflowCoordinator
        let deviceCoordinator: DeviceFirmwareUpdateCoordinator
        let coordinator: ScreenFirmwareUpdateCoordinator
        let imageInspector: any ScreenFirmwareImageInspector
        /// OTA control plane handler: the CLI socket is served by the helper at the original fixed path (delivered back via IPC).
        let controlHandler: ScreenFirmwareUpdateControlHandler
        /// Remote staging slot (in-package directory fallback): the landing point of applyRemoteFiles in the remote distribution flow.
        /// The user update page recognizes only the remote verdict; the built-in fallback serves only the engineering control channel (screen-ota / esp32 scripts);
        /// the default build's built-in directory is an empty manifest, so when the engineering channel carries no image path it too can only use remote staging.
        let mergedFirmwareCatalog: MergedDeviceFirmwareCatalog
    }

    static func make(
        provider: any FirmwareMaintenanceSessionStarter,
        deviceInspector: any ScreenFirmwareDeviceInspector,
        deviceRestarter: any ScreenFirmwareDeviceRestartPort,
        currentScreenEndpoint: @escaping @Sendable () async -> DeviceEndpointSnapshot?,
        isVoiceBusy: @escaping @Sendable () async -> Bool,
        journalURL: URL = activationJournalURL(),

    ) -> Result {
        let maintenance = DeviceRuntimeIPCFirmwareMaintenance(provider: provider)
        let micJournal = MicFirmwareActivationJournal(url: journalURL.deletingLastPathComponent()
            .appendingPathComponent("mic-activation.json"))
        let transfer = ScreenFirmwareMaintenanceTransfer(provider: provider)
        let journal = ScreenFirmwareActivationJournal(fileURL: journalURL)
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: deviceInspector,
            activationJournal: journal,
            currentScreenEndpoint: currentScreenEndpoint,
            restartDevice: {
                try await deviceRestarter.restartCurrentDevice()
            },
            validatePeripheralActivation: {
                guard try await micJournal.load() == nil else { throw DeviceFirmwareUpdateError.unresolvedActivation }
                // The precondition for P4 application OTA / restart is only Mac↔P4 online; a pending TX/RX activation
                // journal still blocks. The connection check for TX/RX's own upgrades is done in installMic.
            }
        )
        let imageInspector = ESP32P4FirmwareImageInspector(policy: .init(
            maximumImageSize: 5 * 1024 * 1024,
            allowedProjectNames: ["lvgl_demo_v9"]
        ))
        let hallCoordinator = WirelessHallCalibrationCoordinator(
            screen: coordinator, provider: DeviceRuntimeIPCWirelessHallCalibrationSessionStarter(provider: provider),
            validateActivation: {
                do {
                    guard try await micJournal.load() == nil else { throw WirelessHallCalibrationError.unresolvedActivation }
                } catch { throw WirelessHallCalibrationError.unresolvedActivation }
            }, isVoiceBusy: isVoiceBusy
        )
        let initializationCoordinator = DeviceInitializationCoordinator(
            screen: coordinator, provider: DeviceRuntimeIPCInitializationSessionStarter(provider: provider),
            validateActivation: {
                do {
                    guard try await micJournal.load() == nil else { throw DeviceInitializationError.unresolvedActivation }
                } catch { throw DeviceInitializationError.unresolvedActivation }
            },
            isVoiceBusy: isVoiceBusy
        )
        let firmwareBundleURL = Bundle.main.url(forResource: "DeviceFirmware", withExtension: "bundle")
        let firmwareResources = firmwareBundleURL.flatMap { Bundle(url: $0)?.resourceURL }
        let bundledFirmware = BundledDeviceFirmwareCatalog(resourcesURL: firmwareResources)
        let mergedFirmware = MergedDeviceFirmwareCatalog(bundled: bundledFirmware)
        let assetsInspector = ScreenUIAssetImageInspector()
        let deviceCoordinator = DeviceFirmwareUpdateCoordinator(screen: coordinator, controller: maintenance,
            screenInspector: imageInspector, assetsInspector: assetsInspector,
            micInspector: TXRXFirmwareImageInspector(), provider: MicFirmwareMaintenanceSessionStarter(provider: provider),
            journal: micJournal, bundledFirmware: { try mergedFirmware.files(for: $0) })
        let workflowCoordinator = DeviceFirmwareWorkflowCoordinator(device: deviceCoordinator, screen: coordinator,
            controller: maintenance, display: maintenance, availableTargets: { try mergedFirmware.availableTargets() })
        let controlHandler = ScreenFirmwareUpdateControlHandler(
            coordinator: coordinator,
            hallCoordinator: hallCoordinator,
            deviceCoordinator: deviceCoordinator,
            workflowCoordinator: workflowCoordinator,
            imageInspector: imageInspector,
            assetsInspector: assetsInspector,
            inspectTXUSB: {
                try await ScreenTXUSBDiagnostics.query(provider: provider)
            }
        )

        return Result(
            hallCoordinator: hallCoordinator,
            initializationCoordinator: initializationCoordinator,
            workflowCoordinator: workflowCoordinator,
            deviceCoordinator: deviceCoordinator,
            coordinator: coordinator,
            imageInspector: imageInspector,
            controlHandler: controlHandler,
            mergedFirmwareCatalog: mergedFirmware
        )
    }

    static func activationJournalURL(fileManager: FileManager = .default) -> URL {
        activationJournalURL(applicationSupportDirectory: AppSupportPaths.applicationSupportDirectory(fileManager: fileManager))
    }

    static func activationJournalURL(
        applicationSupportDirectory: URL
    ) -> URL {
        AppSupportPaths.firmwareUpdateDirectory(in: applicationSupportDirectory)
            .appendingPathComponent("screen-activation.json", isDirectory: false)
    }
}

@MainActor
final class ScreenRuntimeLifecycle {
    private let startDisplayRuntime: @MainActor () -> Void
    private let stopDisplayRuntime: @MainActor () async -> Void

    private var lifecycleEpoch: UInt64 = 0
    private var startupTask: Task<Void, Never>?
    private var shouldRun = false
    private var isStopping = false

    init(
        startDisplayRuntime: @escaping @MainActor () -> Void,
        stopDisplayRuntime: @escaping @MainActor () async -> Void
    ) {
        self.startDisplayRuntime = startDisplayRuntime
        self.stopDisplayRuntime = stopDisplayRuntime
    }

    func start() {
        guard !shouldRun, !isStopping else { return }
        shouldRun = true
        lifecycleEpoch &+= 1
        let epoch = lifecycleEpoch
        startupTask = Task { [weak self] in
            await self?.performStart(epoch: epoch)
        }
    }

    func stop() async {
        guard !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        shouldRun = false
        lifecycleEpoch &+= 1
        let task = startupTask
        task?.cancel()
        await task?.value
        startupTask = nil

        await stopDisplayRuntime()
    }

    private func performStart(epoch: UInt64) async {
        if shouldRun, lifecycleEpoch == epoch, !Task.isCancelled {
            startDisplayRuntime()
        }

        if lifecycleEpoch == epoch {
            startupTask = nil
        }
    }
}
