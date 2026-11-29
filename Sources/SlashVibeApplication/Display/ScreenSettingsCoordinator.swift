import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor ScreenSettingsCoordinator {
    private struct PendingRequest: Sendable, Equatable {
        let id: UInt32
        let kind: ScreenSettingsCommandKind
    }

    /// Host-side brightness configuration (desired value): the host holds it, and sends it down to the device once on each write and once on each connection ready.
    /// Defaults to empty, meaning the host does not persist it and the desired value is valid only within this process.
    public struct BrightnessStore: Sendable {
        public let load: @Sendable () -> UInt8?
        public let persist: @Sendable (UInt8) -> Void

        public init(load: @escaping @Sendable () -> UInt8?, persist: @escaping @Sendable (UInt8) -> Void) {
            self.load = load
            self.persist = persist
        }

        public static let none = BrightnessStore(load: { nil }, persist: { _ in })
    }

    private let transport: any ScreenSettingsTransport
    private let soundAssetPreparer: (any ScreenSoundAssetPreparer)?
    private let responseTimeout: Duration
    private let maximumSendAttempts: Int
    private let retryBackoff: Duration
    private let brightnessStore: BrightnessStore
    private var connectionTask: Task<Void, Never>?
    private var responseTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<ScreenSettingsSyncSnapshot>.Continuation] = [:]
    private var currentSnapshot = ScreenSettingsSyncSnapshot.reconnecting
    private var pendingRequest: PendingRequest?
    private var nextRequestID: UInt32 = 1
    private var isReady = false
    private var supportsConfig = false
    private var supportsSoundAssets = false
    private var activeBindingGeneration: EndpointBindingGeneration?
    private var hasUncertainPatch = false

    public init(
        transport: any ScreenSettingsTransport,
        soundAssetPreparer: (any ScreenSoundAssetPreparer)? = nil,
        responseTimeout: Duration = .seconds(2),
        maximumSendAttempts: Int = 3,
        retryBackoff: Duration = .milliseconds(100),
        brightnessStore: BrightnessStore = .none
    ) {
        self.transport = transport
        self.soundAssetPreparer = soundAssetPreparer
        self.responseTimeout = responseTimeout
        self.maximumSendAttempts = max(1, maximumSendAttempts)
        self.retryBackoff = retryBackoff
        self.brightnessStore = brightnessStore
        if let stored = brightnessStore.load(), Self.isValidBrightness(stored) {
            desiredBrightness = stored
            hasPendingBrightnessDelivery = true
        }
    }

    deinit {
        connectionTask?.cancel()
        responseTask?.cancel()
        timeoutTask?.cancel()
    }

    public func start() {
        guard connectionTask == nil, responseTask == nil else { return }
        let connectionStates = transport.connectionStates
        let settingsResponses = transport.settingsResponses
        connectionTask = Task { [weak self] in
            for await state in connectionStates {
                guard !Task.isCancelled else { return }
                await self?.ingestConnection(state)
            }
        }
        responseTask = Task { [weak self] in
            for await response in settingsResponses {
                guard !Task.isCancelled else { return }
                await self?.ingestResponse(response)
            }
        }
    }

    public func stop() {
        connectionTask?.cancel()
        responseTask?.cancel()
        timeoutTask?.cancel()
        connectionTask = nil
        responseTask = nil
        timeoutTask = nil
        pendingRequest = nil
    }

    public func snapshot() -> ScreenSettingsSyncSnapshot { currentSnapshot }

    public func makeSnapshotStream() -> AsyncStream<ScreenSettingsSyncSnapshot> {
        let id = UUID()
        let initial = currentSnapshot
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
            continuation.yield(initial)
        }
    }

    public func updateDraft(_ values: ScreenSettingsValues) {
        guard currentSnapshot.authoritative != nil,
              currentSnapshot.phase == .loaded || currentSnapshot.phase == .error else { return }
        publish(ScreenSettingsSyncSnapshot(
            phase: .loaded,
            authoritative: currentSnapshot.authoritative,
            draft: values,
            pendingRequestID: nil,
            failure: nil
        ))
    }

    public func reload() async {
        guard isReady, supportsConfig, pendingRequest == nil else { return }
        await requestSnapshot(
            preservingOutcomeUnknown: hasUncertainPatch,
            failure: hasUncertainPatch ? currentSnapshot.failure ?? .transport : nil
        )
    }

    @discardableResult
    public func uploadSoundAsset(
        slot: ScreenSoundSlot,
        from url: URL
    ) async -> Bool {
        guard isReady,
              supportsSoundAssets,
              let soundAssetPreparer else { return false }
        do {
            let pcm = try await soundAssetPreparer.preparePCM(
                from: url,
                maximumDurationSeconds: slot.maximumDurationSeconds
            )
            try await transport.uploadSoundAsset(
                slot: slot,
                pcm: pcm,
                requestID: allocateRequestID()
            )
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func clearSoundAsset(slot: ScreenSoundSlot) async -> Bool {
        guard isReady, supportsSoundAssets else { return false }
        do {
            try await transport.clearSoundAsset(
                slot: slot,
                requestID: allocateRequestID()
            )
            return true
        } catch {
            return false
        }
    }

    public func soundAssetsAvailable() -> Bool {
        isReady && supportsSoundAssets
    }

    public func save() async {
        guard let draft = currentSnapshot.draft else { return }
        await save(draft)
    }

    /// P4 cue sound switch entry, with no UI dependency. Only modifies soundEffects and does not change settings such as the startup sound.
    /// Returns whether the request is accepted; device confirmation/failure follows the snapshot. Rejected when unsynced, busy, or with an unsaved draft.
    @discardableResult
    public func setSoundEffectsEnabled(_ enabled: Bool) async -> Bool {
        guard isReady, supportsConfig, pendingRequest == nil,
              currentSnapshot.phase == .loaded,
              let authoritative = currentSnapshot.authoritative,
              currentSnapshot.draft == authoritative.values else { return false }
        var values = authoritative.values
        values.soundEffectsEnabled = enabled
        await save(values)
        return true
    }

    /// Screen brightness write entry, with no UI dependency: the host idempotently pushes its own configuration to the device, without reading back or waiting for
    /// confirmation to accept the next one. The desired value first lands in the host configuration and is then reconciled; when the device is temporarily unreachable, a request is in flight, or there is
    /// an unsaved draft (drafts belong to the save flow of the screen settings section), it only records and does not send, and resends after the snapshot read-back or confirmation
    /// reply. Rejected when the value is out of range (20…100, protocol quantization).
    @discardableResult
    public func setBrightness(_ percent: UInt8) async -> Bool {
        guard Self.isValidBrightness(percent) else { return false }
        recordDesiredBrightness(percent)
        await flushBrightness()
        return true
    }

    /// Desired brightness: decided by the host configuration; if the device value differs from it, it is resent after the next snapshot read-back or confirmation reply.
    private var desiredBrightness: UInt8?
    /// The desired value still has one send not yet sent out. Set on each write of the desired value or each connection ready, and cleared after sending:
    /// a reconcile snapshot after device rejection or packet loss does not trigger another send, avoiding a resend loop without backoff;
    /// the conflict reply is the exception — it carries its own new snapshot, and resending once by the new revision converges.
    private var hasPendingBrightnessDelivery = false

    private func recordDesiredBrightness(_ percent: UInt8) {
        guard desiredBrightness != percent else { return }
        desiredBrightness = percent
        hasPendingBrightnessDelivery = true
        brightnessStore.persist(percent)
    }

    private func flushBrightness() async {
        guard isReady, supportsConfig, pendingRequest == nil,
              let authoritative = currentSnapshot.authoritative,
              currentSnapshot.draft == authoritative.values,
              let desired = desiredBrightness,
              hasPendingBrightnessDelivery else { return }
        hasPendingBrightnessDelivery = false
        if desired == authoritative.values.brightnessPercent { return }
        var values = authoritative.values
        values.brightnessPercent = desired
        // An in-flight write does not land in the draft: draft divergence belongs only to the screen settings section's save flow.
        await save(values, keepsUnsavedDraft: true)
    }

    private func save(
        _ draft: ScreenSettingsValues, keepsUnsavedDraft: Bool = false
    ) async {
        guard isReady,
              supportsConfig,
              pendingRequest == nil,
              let authoritative = currentSnapshot.authoritative else { return }
        let mask = Self.changedFields(from: authoritative.values, to: draft)
        guard !mask.isEmpty else { return }
        // The brightness configuration belongs to the host: the brightness saved in the screen settings section is also user configuration, and reconciliation takes it as authoritative.
        if mask.contains(.brightness) {
            if !keepsUnsavedDraft { recordDesiredBrightness(draft.brightnessPercent) }
            hasPendingBrightnessDelivery = false
        }
        let shownDraft = keepsUnsavedDraft ? (currentSnapshot.draft ?? draft) : draft
        guard Self.isValid(draft) else {
            publish(ScreenSettingsSyncSnapshot(
                phase: .error,
                authoritative: authoritative,
                draft: shownDraft,
                pendingRequestID: nil,
                failure: .response(status: .invalidValue, detail: 0)
            ))
            return
        }

        let requestID = allocateRequestID()
        let request = PendingRequest(id: requestID, kind: .applyPatch)
        pendingRequest = request
        publish(ScreenSettingsSyncSnapshot(
            phase: .saving,
            authoritative: authoritative,
            draft: shownDraft,
            pendingRequestID: requestID,
            failure: nil
        ))
        let command = ScreenSettingsCommand(
            kind: .applyPatch,
            requestID: requestID,
            expectedRevision: authoritative.revision,
            fieldMask: mask,
            values: draft
        )
        await sendAttempt(command, for: request, attempt: 1)
    }

    private func ingestConnection(_ state: ScreenConnectionState) async {
        switch state.phase {
        case .ready:
            if isReady, activeBindingGeneration == state.bindingGeneration {
                supportsConfig = state.deviceInfo?.supportsConfigSyncV2 == true
                supportsSoundAssets =
                    state.deviceInfo?.soundAssetsSupported == true
                return
            }
            isReady = true
            activeBindingGeneration = state.bindingGeneration
            supportsConfig = state.deviceInfo?.supportsConfigSyncV2 == true
            supportsSoundAssets = state.deviceInfo?.soundAssetsSupported == true
            guard supportsConfig else {
                cancelPendingForDisconnect()
                publish(ScreenSettingsSyncSnapshot(
                    phase: .unsupported,
                    authoritative: currentSnapshot.authoritative,
                    draft: currentSnapshot.draft,
                    pendingRequestID: nil,
                    failure: nil
                ))
                return
            }
            if pendingRequest != nil { cancelPendingForDisconnect() }
            if let stored = brightnessStore.load(), Self.isValidBrightness(stored) {
                recordDesiredBrightness(stored)
            }
            // When the previous write result is unknown, a reconnect only reconciles and adopts the device value, without resending brightness.
            hasPendingBrightnessDelivery = desiredBrightness != nil && !hasUncertainPatch
            await requestSnapshot(
                preservingOutcomeUnknown: hasUncertainPatch,
                failure: hasUncertainPatch ? currentSnapshot.failure ?? .transport : nil
            )
        case .disconnected, .discovering, .connecting, .degraded, .failed:
            isReady = false
            supportsConfig = false
            supportsSoundAssets = false
            cancelPendingForDisconnect()
            publish(ScreenSettingsSyncSnapshot(
                phase: hasUncertainPatch ? .outcomeUnknown : .reconnecting,
                authoritative: currentSnapshot.authoritative,
                draft: currentSnapshot.draft,
                pendingRequestID: nil,
                failure: hasUncertainPatch ? .transport : nil
            ))
        }
    }

    private func requestSnapshot(
        preservingOutcomeUnknown: Bool,
        failure: ScreenSettingsFailure? = nil
    ) async {
        guard pendingRequest == nil else { return }
        let requestID = allocateRequestID()
        let request = PendingRequest(id: requestID, kind: .getSnapshot)
        pendingRequest = request
        publish(ScreenSettingsSyncSnapshot(
            phase: preservingOutcomeUnknown ? .outcomeUnknown : .reconnecting,
            authoritative: currentSnapshot.authoritative,
            draft: currentSnapshot.draft,
            pendingRequestID: requestID,
            failure: preservingOutcomeUnknown ? failure ?? .transport : nil
        ))
        let command = ScreenSettingsCommand(
            kind: .getSnapshot,
            requestID: requestID,
            values: .wireDefaults
        )
        await sendAttempt(command, for: request, attempt: 1)
    }

    private func ingestResponse(_ response: ScreenSettingsResponse) async {
        guard let completedRequest = pendingRequest,
              completedRequest.id == response.requestID,
              (completedRequest.kind == .getSnapshot && response.kind == .snapshot)
                || (completedRequest.kind == .applyPatch && response.kind == .patchResult) else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        pendingRequest = nil

        if response.status == .ok {
            hasUncertainPatch = false
            publish(ScreenSettingsSyncSnapshot(
                phase: .loaded,
                authoritative: response.authoritativeSnapshot,
                draft: response.authoritativeSnapshot.values,
                pendingRequestID: nil,
                failure: nil
            ))
            // Both a snapshot read-back and a confirmation reply trigger a resend: the desired brightness catches up with the device value this way.
            await flushBrightness()
        } else if response.status == .revisionConflict, completedRequest.kind == .applyPatch {
            hasUncertainPatch = false
            publish(ScreenSettingsSyncSnapshot(
                phase: .error,
                authoritative: response.authoritativeSnapshot,
                draft: currentSnapshot.draft ?? response.authoritativeSnapshot.values,
                pendingRequestID: nil,
                failure: .response(status: response.status, detail: response.detail)
            ))
            // The conflict reply carries a new authoritative snapshot: the desired value converges by resending once with the new revision.
            hasPendingBrightnessDelivery = desiredBrightness != nil
            await flushBrightness()
        } else if completedRequest.kind == .applyPatch,
                  Self.requiresReconciliation(response.status) {
            await beginOutcomeUnknownReconciliation(
                failure: .response(status: response.status, detail: response.detail)
            )
        } else {
            publish(ScreenSettingsSyncSnapshot(
                phase: hasUncertainPatch ? .outcomeUnknown : .error,
                authoritative: currentSnapshot.authoritative,
                draft: currentSnapshot.draft,
                pendingRequestID: nil,
                failure: .response(status: response.status, detail: response.detail)
            ))
        }
    }

    private func sendAttempt(
        _ command: ScreenSettingsCommand,
        for request: PendingRequest,
        attempt: Int
    ) async {
        guard pendingRequest == request else { return }
        do {
            try await transport.sendSettingsCommand(command)
            guard pendingRequest == request else { return }
            scheduleResponseTimeout(for: request, command: command, attempt: attempt)
        } catch {
            guard pendingRequest == request else { return }
            if attempt < maximumSendAttempts {
                scheduleRetry(for: request, command: command, attempt: attempt + 1)
            } else {
                await finishTransportFailure(for: request)
            }
        }
    }

    private func scheduleResponseTimeout(
        for request: PendingRequest,
        command: ScreenSettingsCommand,
        attempt: Int
    ) {
        timeoutTask?.cancel()
        let responseTimeout = responseTimeout
        let retryBackoff = retryBackoff
        let maximumSendAttempts = maximumSendAttempts
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: responseTimeout)
            guard !Task.isCancelled else { return }
            if attempt < maximumSendAttempts {
                try? await Task.sleep(for: retryBackoff)
                guard !Task.isCancelled else { return }
                await self?.sendAttempt(command, for: request, attempt: attempt + 1)
            } else {
                await self?.requestTimedOut(request)
            }
        }
    }

    private func scheduleRetry(
        for request: PendingRequest,
        command: ScreenSettingsCommand,
        attempt: Int
    ) {
        timeoutTask?.cancel()
        let retryBackoff = retryBackoff
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: retryBackoff)
            guard !Task.isCancelled else { return }
            await self?.sendAttempt(command, for: request, attempt: attempt)
        }
    }

    private func finishTransportFailure(for request: PendingRequest) async {
        guard pendingRequest == request else { return }
        pendingRequest = nil
        if request.kind == .applyPatch {
            await beginOutcomeUnknownReconciliation(failure: .transport)
            return
        }
        publish(ScreenSettingsSyncSnapshot(
            phase: hasUncertainPatch ? .outcomeUnknown : .error,
            authoritative: currentSnapshot.authoritative,
            draft: currentSnapshot.draft,
            pendingRequestID: nil,
            failure: .transport
        ))
    }

    private func requestTimedOut(_ request: PendingRequest) async {
        guard pendingRequest == request else { return }
        pendingRequest = nil
        if request.kind == .applyPatch {
            await beginOutcomeUnknownReconciliation(failure: .responseTimeout)
        } else {
            publish(ScreenSettingsSyncSnapshot(
                phase: hasUncertainPatch ? .outcomeUnknown : .error,
                authoritative: currentSnapshot.authoritative,
                draft: currentSnapshot.draft,
                pendingRequestID: nil,
                failure: .responseTimeout
            ))
        }
    }

    private func cancelPendingForDisconnect() {
        timeoutTask?.cancel()
        timeoutTask = nil
        if pendingRequest?.kind == .applyPatch { hasUncertainPatch = true }
        pendingRequest = nil
    }

    private func beginOutcomeUnknownReconciliation(
        failure: ScreenSettingsFailure
    ) async {
        hasUncertainPatch = true
        publish(ScreenSettingsSyncSnapshot(
            phase: .outcomeUnknown,
            authoritative: currentSnapshot.authoritative,
            draft: currentSnapshot.draft,
            pendingRequestID: nil,
            failure: failure
        ))
        guard isReady, supportsConfig, pendingRequest == nil else { return }
        await requestSnapshot(preservingOutcomeUnknown: true, failure: failure)
    }

    private func publish(_ snapshot: ScreenSettingsSyncSnapshot) {
        guard currentSnapshot != snapshot else { return }
        currentSnapshot = snapshot
        for continuation in continuations.values { continuation.yield(snapshot) }
    }

    private func removeContinuation(_ id: UUID) { continuations.removeValue(forKey: id) }

    private func allocateRequestID() -> UInt32 {
        let result = nextRequestID
        nextRequestID &+= 1
        if nextRequestID == 0 { nextRequestID = 1 }
        return result
    }

    private static func changedFields(
        from old: ScreenSettingsValues,
        to new: ScreenSettingsValues
    ) -> ScreenSettingsFieldMask {
        var mask: ScreenSettingsFieldMask = []
        if old.joystickOrientation != new.joystickOrientation { mask.insert(.joystickOrientation) }
        if old.brightnessPercent != new.brightnessPercent { mask.insert(.brightness) }
        if old.soundEffectsEnabled != new.soundEffectsEnabled { mask.insert(.soundEffects) }
        if old.startupSoundEnabled != new.startupSoundEnabled { mask.insert(.startupSound) }
        if old.startupPreset != new.startupPreset { mask.insert(.startupPreset) }
        return mask
    }

    private static func isValid(_ values: ScreenSettingsValues) -> Bool {
        isValidBrightness(values.brightnessPercent)
    }

    private static func isValidBrightness(_ percent: UInt8) -> Bool {
        (20...100).contains(percent)
    }

    private static func requiresReconciliation(_ status: ScreenSettingsStatus) -> Bool {
        status == .busy || status == .applyFailed || status == .persistFailed
    }
}
