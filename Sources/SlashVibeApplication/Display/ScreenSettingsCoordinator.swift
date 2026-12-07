import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor ScreenSettingsCoordinator {
    public enum SpeakerGainOwner: Sendable, Equatable {
        case unknown
        case host
        case screen
    }

    private struct SpeakerVolumeIntent: Sendable, Equatable {
        let basisPoints: UInt16
        var isMigration = false
        var retried = false
    }

    private struct PendingRequest: Sendable, Equatable {
        let id: UInt32
        let kind: ScreenSettingsCommandKind
        var speakerVolume: SpeakerVolumeIntent?
        var isSpeakerVolumeReadback = false

        var isSpeakerVolumeRequest: Bool { speakerVolume != nil || isSpeakerVolumeReadback }
    }

    private static let speakerVolumeReadbackLimit = 6

    /// The host owns the desired brightness and sends it on each change and when the connection becomes ready.
    /// Without a preference store, the desired value lasts for the current process.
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
    private let responseTimeout: Duration
    private let maximumSendAttempts: Int
    private let retryBackoff: Duration
    private let brightnessStore: BrightnessStore
    private let legacyHostGainBasisPoints: @Sendable () -> UInt16?
    private let speakerRouteChanged: @Sendable (UInt64?, SpeakerGainOwner) -> Void
    private let speakerVolumeReadbackDelay: Duration
    private let log: @Sendable (String, LogLevel) -> Void
    private var connectionTask: Task<Void, Never>?
    private var responseTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<ScreenSettingsSyncSnapshot>.Continuation] = [:]
    private var currentSnapshot = ScreenSettingsSyncSnapshot.reconnecting
    private var pendingRequest: PendingRequest?
    private var nextRequestID: UInt32 = 1
    private var isReady = false
    private var supportsConfig = false
    private var activeBindingGeneration: EndpointBindingGeneration?
    private var activePhysicalUSBRegistryID: UInt64?
    private var hasUncertainPatch = false
    private var deferredSettingsSave: ScreenSettingsValues?
    private var pendingSpeakerVolume: SpeakerVolumeIntent?
    private var speakerVolumeConfirmation: UInt16?
    private var speakerVolumeReadbackTask: Task<Void, Never>?
    private var speakerVolumeReadsRemaining = ScreenSettingsCoordinator.speakerVolumeReadbackLimit
    private var speakerVolumeRead = false
    private var speakerVolumeFailed = false
    private var triedSpeakerVolumeMigration = false

    public init(
        transport: any ScreenSettingsTransport,
        responseTimeout: Duration = .seconds(2),
        maximumSendAttempts: Int = 3,
        retryBackoff: Duration = .milliseconds(100),
        brightnessStore: BrightnessStore = .none,
        legacyHostGainBasisPoints: @escaping @Sendable () -> UInt16? = { nil },
        speakerRouteChanged: @escaping @Sendable (UInt64?, SpeakerGainOwner) -> Void = { _, _ in },
        speakerVolumeReadbackDelay: Duration = .milliseconds(250),
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.transport = transport
        self.responseTimeout = responseTimeout
        self.maximumSendAttempts = max(1, maximumSendAttempts)
        self.retryBackoff = retryBackoff
        self.brightnessStore = brightnessStore
        self.legacyHostGainBasisPoints = legacyHostGainBasisPoints
        self.speakerRouteChanged = speakerRouteChanged
        self.speakerVolumeReadbackDelay = speakerVolumeReadbackDelay
        self.log = log
        if let stored = brightnessStore.load(), Self.isValidBrightness(stored) {
            desiredBrightness = stored
            hasPendingBrightnessDelivery = true
        }
    }

    deinit {
        connectionTask?.cancel()
        responseTask?.cancel()
        timeoutTask?.cancel()
        speakerVolumeReadbackTask?.cancel()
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
        deferredSettingsSave = nil
        isReady = false
        supportsConfig = false
        activeBindingGeneration = nil
        resetSpeakerVolumeBinding()
        speakerRouteChanged(nil, .unknown)
        publish(currentSnapshot)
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
        speakerVolumeReadsRemaining = Self.speakerVolumeReadbackLimit
        await requestSnapshot(
            preservingOutcomeUnknown: hasUncertainPatch,
            failure: hasUncertainPatch ? currentSnapshot.failure ?? .transport : nil
        )
    }

    public func save() async {
        guard let draft = currentSnapshot.draft else { return }
        if pendingRequest?.isSpeakerVolumeRequest == true {
            deferredSettingsSave = draft
            return
        }
        await save(draft)
    }

    private func drainSettingsWrites() async {
        guard isReady, pendingRequest == nil, !hasUncertainPatch else { return }
        if let draft = deferredSettingsSave {
            deferredSettingsSave = nil
            await save(draft)
        }
        await flushBrightness()
        await flushSpeakerVolume()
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

    public func setSpeakerVolume(_ basisPoints: UInt16, bindingGeneration: EndpointBindingGeneration) async {
        let isReconcilingVolume = pendingRequest?.isSpeakerVolumeReadback == true && speakerVolumeConfirmation != nil
        guard isReady, activeBindingGeneration == bindingGeneration, speakerVolumeRead || isReconcilingVolume,
              basisPoints <= ScreenSpeakerVolumeReading.maximumBasisPoints,
              let volume = currentSnapshot.authoritative?.speakerVolume,
              volume.state != .unavailable else { return }
        pendingSpeakerVolume = SpeakerVolumeIntent(basisPoints: basisPoints)
        speakerVolumeReadsRemaining = Self.speakerVolumeReadbackLimit
        speakerVolumeFailed = false
        publish(currentSnapshot)
        await drainSettingsWrites()
    }

    private func resetSpeakerVolumeBinding() {
        speakerVolumeReadbackTask?.cancel()
        speakerVolumeReadbackTask = nil
        pendingSpeakerVolume = nil
        speakerVolumeConfirmation = nil
        speakerVolumeReadsRemaining = Self.speakerVolumeReadbackLimit
        speakerVolumeRead = false
        speakerVolumeFailed = false
        triedSpeakerVolumeMigration = false
        activePhysicalUSBRegistryID = nil
    }

    private func observeSpeakerVolume(_ volume: ScreenSpeakerVolumeReading?) {
        speakerVolumeRead = true
        let gainOwner: SpeakerGainOwner = volume == nil || volume?.state == .unset ? .host : .screen
        speakerRouteChanged(activePhysicalUSBRegistryID, gainOwner)
        if !triedSpeakerVolumeMigration, volume?.state == .unset, volume?.persistence == .stored,
           pendingSpeakerVolume == nil, let legacy = legacyHostGainBasisPoints(),
           legacy <= ScreenSpeakerVolumeReading.maximumBasisPoints {
            triedSpeakerVolumeMigration = true
            pendingSpeakerVolume = SpeakerVolumeIntent(basisPoints: legacy, isMigration: true)
        }
        if volume?.persistence == .stored, let target = speakerVolumeConfirmation {
            speakerVolumeFailed = volume?.state != .set || volume?.basisPoints != target
            speakerVolumeConfirmation = nil
            if speakerVolumeFailed { log("Screen did not confirm the requested speaker volume", .warning) }
        }
    }

    private var hasSpeakerVolumeWork: Bool { pendingSpeakerVolume != nil || speakerVolumeConfirmation != nil }

    private func flushSpeakerVolume() async {
        guard isReady, pendingRequest == nil, speakerVolumeRead, let activeBindingGeneration,
              let authoritative = currentSnapshot.authoritative,
              let volume = authoritative.speakerVolume, volume.state != .unavailable else { return }
        guard hasSpeakerVolumeWork else { return }
        if volume.persistence != .stored {
            if speakerVolumeReadsRemaining == 0 { failSpeakerVolumeReadback() }
            else { scheduleSpeakerVolumeReadback() }
            return
        }
        speakerVolumeReadbackTask?.cancel()
        speakerVolumeReadbackTask = nil
        guard let intent = pendingSpeakerVolume else { return }
        pendingSpeakerVolume = nil
        speakerVolumeFailed = false
        if volume.state == .set && (intent.isMigration || volume.basisPoints == intent.basisPoints) {
            publish(currentSnapshot)
            return
        }

        speakerVolumeConfirmation = intent.basisPoints
        let request = PendingRequest(id: allocateRequestID(), kind: .applyPatch, speakerVolume: intent)
        pendingRequest = request
        if volume.state == .unset { speakerRouteChanged(activePhysicalUSBRegistryID, .unknown) }
        publish(currentSnapshot)
        await sendAttempt(ScreenSettingsCommand(
            kind: .applyPatch,
            requestID: request.id,
            expectedRevision: authoritative.revision,
            values: authoritative.values,
            speakerVolumeBasisPoints: intent.basisPoints,
            expectedBindingGeneration: activeBindingGeneration
        ), for: request, attempt: 1)
    }

    private func scheduleSpeakerVolumeReadback() {
        guard speakerVolumeReadbackTask == nil, speakerVolumeReadsRemaining > 0 else { return }
        speakerVolumeReadbackTask = Task { [weak self, speakerVolumeReadbackDelay] in
            try? await Task.sleep(for: speakerVolumeReadbackDelay)
            guard !Task.isCancelled else { return }
            await self?.readBackSpeakerVolume()
        }
    }

    private func readBackSpeakerVolume() async {
        speakerVolumeReadbackTask = nil
        guard isReady, pendingRequest == nil, hasSpeakerVolumeWork else { return }
        if speakerVolumeReadsRemaining > 0 { speakerVolumeReadsRemaining -= 1 }
        await requestSnapshot(preservingOutcomeUnknown: false, speakerVolumeReadback: true)
    }

    private func speakerVolumeStatus(
        for snapshot: ScreenSettingsSyncSnapshot
    ) -> ScreenSpeakerVolumeStatus {
        guard isReady else { return .unknown }
        guard supportsConfig else { return .legacy }
        guard speakerVolumeRead else { return speakerVolumeFailed ? .unsaved(nil) : .unknown }
        guard let volume = snapshot.authoritative?.speakerVolume else { return .legacy }
        if volume.state == .unavailable { return .unavailable }
        if speakerVolumeFailed || volume.persistence == .failed || volume.persistence == .unknown {
            return .unsaved(volume.basisPoints)
        }
        if let pending = pendingSpeakerVolume { return .saving(pending.basisPoints) }
        if let target = speakerVolumeConfirmation { return .saving(target) }
        if volume.persistence == .pending { return .saving(volume.basisPoints) }
        return .ready(volume.basisPoints)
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
            let supportsConfig = state.deviceInfo?.supportsConfigSyncV2 == true
            if isReady, activeBindingGeneration == state.bindingGeneration,
               activePhysicalUSBRegistryID == state.physicalUSBRegistryID,
               self.supportsConfig == supportsConfig { return }
            resetSpeakerVolumeBinding()
            isReady = true
            activeBindingGeneration = state.bindingGeneration
            activePhysicalUSBRegistryID = state.physicalUSBRegistryID
            self.supportsConfig = supportsConfig
            speakerRouteChanged(activePhysicalUSBRegistryID, supportsConfig ? .unknown : .host)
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
            resetSpeakerVolumeBinding()
            speakerRouteChanged(nil, .unknown)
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
        failure: ScreenSettingsFailure? = nil,
        speakerVolumeReadback: Bool = false
    ) async {
        guard pendingRequest == nil else { return }
        let requestID = allocateRequestID()
        let request = PendingRequest(id: requestID, kind: .getSnapshot,
                                     isSpeakerVolumeReadback: speakerVolumeReadback)
        pendingRequest = request
        if speakerVolumeReadback {
            publish(currentSnapshot)
        } else {
            publish(ScreenSettingsSyncSnapshot(
                phase: preservingOutcomeUnknown ? .outcomeUnknown : .reconnecting,
                authoritative: currentSnapshot.authoritative,
                draft: currentSnapshot.draft,
                pendingRequestID: requestID,
                failure: preservingOutcomeUnknown ? failure ?? .transport : nil
            ))
        }
        let command = ScreenSettingsCommand(
            kind: .getSnapshot,
            requestID: requestID,
            values: .wireDefaults,
            expectedBindingGeneration: activeBindingGeneration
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

        if completedRequest.speakerVolume != nil || completedRequest.isSpeakerVolumeReadback {
            await ingestSpeakerVolumeResponse(response, request: completedRequest)
            return
        }
        if response.status == .ok {
            observeSpeakerVolume(response.authoritativeSnapshot.speakerVolume)
            hasUncertainPatch = false
            publish(ScreenSettingsSyncSnapshot(
                phase: .loaded,
                authoritative: response.authoritativeSnapshot,
                draft: response.authoritativeSnapshot.values,
                pendingRequestID: nil,
                failure: nil
            ))
            await drainSettingsWrites()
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
            await drainSettingsWrites()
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
            await flushSpeakerVolume()
        }
    }

    private func ingestSpeakerVolumeResponse(
        _ response: ScreenSettingsResponse, request: PendingRequest
    ) async {
        let observed = response.authoritativeSnapshot
        if response.status == .revisionConflict || response.status == .busy,
           var intent = request.speakerVolume {
            speakerVolumeConfirmation = nil
            if pendingSpeakerVolume == nil && (!intent.isMigration || observed.speakerVolume?.state == .unset) {
                if intent.retried {
                    speakerVolumeFailed = true
                } else {
                    intent.retried = true
                    pendingSpeakerVolume = intent
                }
            }
        } else if response.status != .ok, request.isSpeakerVolumeReadback {
            failSpeakerVolumeReadback()
            await drainSettingsWrites()
            return
        }

        // A rejected volume write carries a fresh readback from the same connection. Read separately only if transport fails without a snapshot.
        observeSpeakerVolume(observed.speakerVolume)
        let oldDraft = currentSnapshot.draft
        let keepsDraft = oldDraft != currentSnapshot.authoritative?.values
        publish(ScreenSettingsSyncSnapshot(
            phase: currentSnapshot.phase,
            authoritative: observed,
            draft: keepsDraft ? oldDraft : observed.values,
            pendingRequestID: nil,
            failure: currentSnapshot.failure
        ))
        await drainSettingsWrites()
    }

    private func reconcileSpeakerVolume() async {
        speakerVolumeRead = false
        speakerVolumeReadbackTask?.cancel()
        speakerVolumeReadbackTask = nil
        publish(currentSnapshot)
        await readBackSpeakerVolume()
    }

    private func failSpeakerVolumeReadback() {
        if speakerVolumeConfirmation != nil { speakerVolumeRead = false }
        speakerVolumeConfirmation = nil
        pendingSpeakerVolume = nil
        speakerVolumeFailed = true
        log("Screen speaker volume readback did not complete", .warning)
        publish(currentSnapshot)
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
            if request.speakerVolume == nil && attempt < maximumSendAttempts {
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
            if request.speakerVolume == nil && attempt < maximumSendAttempts {
                try? await Task.sleep(for: retryBackoff)
                guard !Task.isCancelled else { return }
                await self?.sendAttempt(command, for: request, attempt: attempt + 1)
            } else {
                await self?.finishTransportFailure(for: request, failure: .responseTimeout)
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

    private func finishTransportFailure(for request: PendingRequest, failure: ScreenSettingsFailure = .transport) async {
        guard pendingRequest == request else { return }
        timeoutTask = nil
        pendingRequest = nil
        if request.speakerVolume != nil {
            await reconcileSpeakerVolume()
            return
        }
        if request.isSpeakerVolumeReadback {
            failSpeakerVolumeReadback()
            await drainSettingsWrites()
            return
        }
        if request.kind == .applyPatch {
            await beginOutcomeUnknownReconciliation(failure: failure)
            return
        }
        publish(ScreenSettingsSyncSnapshot(
            phase: hasUncertainPatch ? .outcomeUnknown : .error,
            authoritative: currentSnapshot.authoritative,
            draft: currentSnapshot.draft,
            pendingRequestID: nil,
            failure: failure
        ))
        await flushSpeakerVolume()
    }

    private func cancelPendingForDisconnect() {
        timeoutTask?.cancel()
        timeoutTask = nil
        if pendingRequest?.kind == .applyPatch && pendingRequest?.speakerVolume == nil {
            hasUncertainPatch = true
        }
        pendingRequest = nil
        deferredSettingsSave = nil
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

    private func publish(_ updated: ScreenSettingsSyncSnapshot) {
        var snapshot = updated
        snapshot.pendingRequestID = pendingRequest?.id
        snapshot.speakerVolume = speakerVolumeStatus(for: updated)
        snapshot.speakerVolumeBindingGeneration = isReady ? activeBindingGeneration : nil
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
