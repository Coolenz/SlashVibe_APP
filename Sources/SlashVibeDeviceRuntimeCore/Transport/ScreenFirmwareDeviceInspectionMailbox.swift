import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

actor ScreenFirmwareDeviceInspectionMailbox {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<ScreenDebugInspection, Error>
    }

    private let bindingGeneration: EndpointBindingGeneration
    /// A standalone Recovery registers only control messages; there is no text reply to wait for at address 4.
    private let expectsTextEvidence: Bool
    private var textEvidenceComplete = false
    private var control: CDCFirmwareControlEvidence?
    private var uiAssets: ScreenUIAssetObservation?
    private var uiOTASlots: [String: ScreenUIOTASlotObservation] = [:]
    private var micDiagnostics: ScreenDebugMicDiagnostics?
    private var uptimeMilliseconds: UInt32?
    private var inputDiagnostics: ScreenDebugInputDiagnostics?
    private var perfDiagnostics: ScreenDebugPerfDiagnostics?
    private var hostLinkStatus: String?
    private var hostLinkCounters: String?
    private var hostLinkPipeline: String?
    private var result: Result<ScreenDebugInspection, ScreenFirmwareDeviceInspectionError>?
    private var waiter: Waiter?

    init(bindingGeneration: EndpointBindingGeneration, expectsTextEvidence: Bool) {
        self.bindingGeneration = bindingGeneration
        self.expectsTextEvidence = expectsTextEvidence
    }

    func ingest(_ response: ScreenDebugLine) {
        guard result == nil else { return }
        switch response {
        case .deviceUptime(let uptime):
            uptimeMilliseconds = uptime
        case .uiAssets(let value):
            uiAssets = value
        case .uiOTASlot(let value):
            uiOTASlots[value.slot] = value
        case .hostLinkStatus(let line):
            hostLinkStatus = line
        case .hostLinkCounters(let line):
            hostLinkCounters = line
        case .hostLinkPipeline(let line):
            hostLinkPipeline = line
        case .deviceID:
            // `SVDBG:ID` comes last in the text batch; its reply arriving means the earlier diagnostic lines all went through the same connection.
            textEvidenceComplete = true
        case .micDiagnostics(let diagnostics):
            micDiagnostics = diagnostics.value
        case .inputDiagnostics(let diagnostics):
            inputDiagnostics = diagnostics.value
        case .perfDiagnostics(let diagnostics):
            perfDiagnostics = ScreenDebugPerfDiagnostics(
                page: diagnostics.page ?? perfDiagnostics?.page,
                focus: diagnostics.focus ?? perfDiagnostics?.focus,
                count: diagnostics.count ?? perfDiagnostics?.count,
                phase: diagnostics.phase ?? perfDiagnostics?.phase,
                animationPaused: diagnostics.animationPaused ?? perfDiagnostics?.animationPaused,
                fps: diagnostics.fps ?? perfDiagnostics?.fps,
                low: diagnostics.low ?? perfDiagnostics?.low,
                averageMilliseconds: diagnostics.averageMilliseconds ?? perfDiagnostics?.averageMilliseconds,
                maximumMilliseconds: diagnostics.maximumMilliseconds ?? perfDiagnostics?.maximumMilliseconds,
                refreshTotal: diagnostics.refreshTotal ?? perfDiagnostics?.refreshTotal,
                invalidationTotal: diagnostics.invalidationTotal ?? perfDiagnostics?.invalidationTotal,
                windowsCompleted: diagnostics.windowsCompleted ?? perfDiagnostics?.windowsCompleted,
                sampleMicroseconds: diagnostics.sampleMicroseconds ?? perfDiagnostics?.sampleMicroseconds,
                lvglRunning: diagnostics.lvglRunning ?? perfDiagnostics?.lvglRunning,
                lvglRuntimeMicroseconds32: diagnostics.lvglRuntimeMicroseconds32 ?? perfDiagnostics?.lvglRuntimeMicroseconds32,
                lvglCore: diagnostics.lvglCore ?? perfDiagnostics?.lvglCore,
                overlayEnabled: diagnostics.overlayEnabled ?? perfDiagnostics?.overlayEnabled
            )
        default:
            return
        }
        resolveIfComplete()
    }

    func provide(control evidence: CDCFirmwareControlEvidence) {
        guard result == nil else { return }
        control = evidence
        resolveIfComplete()
    }

    func finish(_ error: ScreenFirmwareDeviceInspectionError) {
        resolve(.failure(error))
    }

    func wait(timeout: Duration) async throws -> ScreenDebugInspection {
        if let result { return try result.get() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let result {
                    continuation.resume(with: result)
                } else {
                    precondition(waiter == nil, "Firmware inspection allows one waiter.")
                    waiter = Waiter(id: id, continuation: continuation)
                    Task {
                        try? await Task.sleep(for: timeout)
                        self.timeout(id: id)
                    }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func resolve(
        _ result: Result<ScreenDebugInspection, ScreenFirmwareDeviceInspectionError>
    ) {
        guard self.result == nil else { return }
        self.result = result
        if let waiter {
            self.waiter = nil
            waiter.continuation.resume(with: result)
        }
    }

    /// Control evidence is complete, and (in a normal app) the closing line of the text batch has arrived.
    private func resolveIfComplete() {
        guard result == nil, let control, !expectsTextEvidence || textEvidenceComplete else { return }
        resolve(.success(ScreenDebugInspection(
            device: ScreenFirmwareDeviceObservation(
                bindingGeneration: bindingGeneration,
                applicationName: control.ota.applicationName,
                version: control.ota.version,
                runningPartition: control.ota.runningPartition,
                configuredPartition: control.ota.configuredPartition,
                health: control.ota.deviceHealth,
                elfSHA256: control.identity.elfSHA256,
                uiAssets: uiAssets,
                uiOTASlots: uiOTASlots.isEmpty ? nil : uiOTASlots.values.sorted { $0.slot < $1.slot }
            ),
            mic: micDiagnostics,
            input: inputDiagnostics,
            perf: perfDiagnostics,
            hostLinkStatus: hostLinkStatus,
            hostLinkCounters: hostLinkCounters,
            hostLinkPipeline: hostLinkPipeline,
            uptimeMilliseconds: uptimeMilliseconds
        )))
    }

    private func cancelWaiter(id: UUID) {
        guard waiter?.id == id else { return }
        let cancelled = waiter
        waiter = nil
        cancelled?.continuation.resume(throwing: CancellationError())
    }

    private func timeout(id: UUID) {
        guard waiter?.id == id, result == nil else { return }
        resolve(.failure(.responseTimeout))
    }
}
