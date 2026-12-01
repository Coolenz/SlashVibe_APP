import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

enum AudioInputRoutingError: Error {
    case microphonePermissionDenied
}

private actor AudioInputRouteTransitionGate {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isLocked {
            isLocked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        guard !waiters.isEmpty else {
            isLocked = false
            return
        }
        waiters.removeFirst().resume()
    }
}

public final class SwitchableAudioInputSource: RoutableAudioInputSource, @unchecked Sendable {
    public let audioLevels: AsyncStream<AudioLevelSample>

    private let systemAudioInputSource: any AudioInputSource
    private let uacAudioInputSource: any AudioInputSource
    private let prefersUACProvider: @Sendable () -> Bool
    private let forcesDeviceMicrophoneForScreenKeyProvider: @Sendable () -> Bool
    private let isUACAvailableProvider: @Sendable () -> Bool
    private let uacDeviceUIDProvider: @Sendable () -> String?
    private let systemDeviceUIDProvider: @Sendable () -> String?
    private let outputSampleRateProvider: @Sendable () -> Int
    private let diagnosticsSink: @Sendable (AudioInputRoutingSnapshot) -> Void
    private let audioLevelsContinuation: AsyncStream<AudioLevelSample>.Continuation
    private var levelForwardingTasks: [Task<Void, Never>] = []
    private var activeRoute: AudioInputRoute?
    private var forcedNextRoute: AudioInputRoute?
    private var pendingFallbackNotice = false
    private var captureSessionID: UInt64 = 0
    private let stateLock = NSLock()
    private let transitionGate = AudioInputRouteTransitionGate()

    public init(
        systemAudioInputSource: any AudioInputSource,
        uacAudioInputSource: (any AudioInputSource)? = nil,
        prefersUACProvider: @escaping @Sendable () -> Bool = { false },
        forcesDeviceMicrophoneForScreenKeyProvider: @escaping @Sendable () -> Bool = { true },
        isUACAvailableProvider: @escaping @Sendable () -> Bool = { false },
        uacDeviceUIDProvider: @escaping @Sendable () -> String? = { nil },
        systemDeviceUIDProvider: @escaping @Sendable () -> String? = { nil },
        outputSampleRateProvider: @escaping @Sendable () -> Int = { 16_000 },
        diagnosticsSink: @escaping @Sendable (AudioInputRoutingSnapshot) -> Void = { _ in }
    ) {
        self.systemAudioInputSource = systemAudioInputSource
        self.uacAudioInputSource = uacAudioInputSource ?? systemAudioInputSource
        self.prefersUACProvider = prefersUACProvider
        self.forcesDeviceMicrophoneForScreenKeyProvider = forcesDeviceMicrophoneForScreenKeyProvider
        self.isUACAvailableProvider = isUACAvailableProvider
        self.uacDeviceUIDProvider = uacDeviceUIDProvider
        self.systemDeviceUIDProvider = systemDeviceUIDProvider
        self.outputSampleRateProvider = outputSampleRateProvider
        self.diagnosticsSink = diagnosticsSink

        var capturedAudioLevelsContinuation: AsyncStream<AudioLevelSample>.Continuation?
        self.audioLevels = AsyncStream { continuation in
            capturedAudioLevelsContinuation = continuation
        }
        self.audioLevelsContinuation = capturedAudioLevelsContinuation!

        levelForwardingTasks = [
            Task { [systemAudioInputSource, audioLevelsContinuation] in
                for await level in systemAudioInputSource.audioLevels {
                    audioLevelsContinuation.yield(level)
                }
            },
        ]
        if let uacAudioInputSource {
            levelForwardingTasks.append(
                Task { [uacAudioInputSource, audioLevelsContinuation] in
                    for await level in uacAudioInputSource.audioLevels {
                        audioLevelsContinuation.yield(level)
                    }
                }
            )
        }
    }

    deinit {
        levelForwardingTasks.forEach { $0.cancel() }
    }

    public func currentRecordPermissionStatus() -> AudioInputPermissionStatus {
        let privacyPermission = systemAudioInputSource.currentRecordPermissionStatus()
        if privacyPermission == .denied {
            return .denied
        }
        if prefersUACProvider() {
            return uacAudioInputSource.currentRecordPermissionStatus()
        }
        return privacyPermission
    }

    public func requestRecordPermission() async -> AudioInputPermissionStatus {
        let privacyPermission = await systemAudioInputSource.requestRecordPermission()
        guard privacyPermission != .denied else { return .denied }
        if prefersUACProvider() {
            let uacPermission = await uacAudioInputSource.requestRecordPermission()
            guard uacPermission != .denied else { return .denied }
        }
        let route = stateLock.withLock {
            resolveRoute(forcedNextRoute: forcedNextRoute)
        }
        hardwareDebugLog("audio route permission route=\(route.rawValue)")
        if route == .system {
            return privacyPermission
        }
        return await audioInputSource(for: route).requestRecordPermission()
    }

    /// A key on the device chooses the device's own microphone when the policy lets the trigger decide
    /// (`forcesDeviceMicrophoneForScreenKeyProvider`, docs/adr/0013-dictation-microphone-policy.md): the next capture is forced onto it,
    /// whatever the Mac-side selection is. Any other hardware source keeps the selected route.
    public func prepare(for source: PhysicalControlSourceKind) async {
        let preparedRoute: AudioInputRoute? =
            source == .screen && forcesDeviceMicrophoneForScreenKeyProvider() ? .uac : nil
        stateLock.withLock { forcedNextRoute = preparedRoute }
        hardwareDebugLog(
            "audio route prepared physicalControlSource=\(source.rawValue) " +
            "route=\(preparedRoute?.rawValue ?? "selected")"
        )
    }

    public func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        await transitionGate.acquire()
        do {
            try Task.checkCancellation()
            let stream = try await startCaptureExclusively()
            await transitionGate.release()
            return stream
        } catch {
            await transitionGate.release()
            throw error
        }
    }

    private func startCaptureExclusively() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        await stopActiveCapture(clearPreparedRoute: false)

        if systemAudioInputSource.currentRecordPermissionStatus() == .denied ||
           (prefersUACProvider() &&
            uacAudioInputSource.currentRecordPermissionStatus() == .denied) {
            throw AudioInputRoutingError.microphonePermissionDenied
        }

        let selection = stateLock.withLock {
            let isForced = forcedNextRoute != nil
            let route = resolveRoute(forcedNextRoute: forcedNextRoute)
            forcedNextRoute = nil
            activeRoute = route
            captureSessionID &+= 1
            return (route, captureSessionID, isForced)
        }
        let route = selection.0
        let sessionID = selection.1
        publishDiagnostics(phase: .starting, route: route, sessionID: sessionID)
        logRoute("start", route: route, sessionID: sessionID)

        do {
            let stream = try await audioInputSource(for: route).startCapture()
            publishDiagnostics(phase: .active, route: route, sessionID: sessionID)
            logRoute("active", route: route, sessionID: sessionID)
            return stream
        } catch {
            // The force-routed microphone is a hardware source the user selected: if it is swapped for another microphone, what the user says into the device
            // would not be received, so failure is terminal.
            guard route == .uac, !selection.2 else {
                clearFailedRoute(route, sessionID: sessionID, error: error)
                throw error
            }
            // Privacy denial is terminal: another microphone must not become a permission bypass.
            guard uacAudioInputSource.currentRecordPermissionStatus() != .denied else {
                clearFailedRoute(route, sessionID: sessionID, error: error)
                throw error
            }
            await uacAudioInputSource.stopCapture()
            let uacFallbackReason = String(describing: error)
            hardwareDebugLog(
                "audio route UAC failed session=\(sessionID); falling back to system error=\(uacFallbackReason)"
            )
            stateLock.withLock { pendingFallbackNotice = true }
            stateLock.withLock { activeRoute = .system }
            do {
                logRoute(
                    "fallback",
                    route: .system,
                    sessionID: sessionID,
                    fallbackReason: uacFallbackReason
                )
                let stream = try await systemAudioInputSource.startCapture()
                publishDiagnostics(
                    phase: .active,
                    route: .system,
                    sessionID: sessionID,
                    fallbackReason: uacFallbackReason
                )
                return stream
            } catch {
                clearFailedRoute(.system, sessionID: sessionID, error: error)
                throw error
            }
        }
    }

    public func stopCapture() async {
        await transitionGate.acquire()
        await stopActiveCapture(clearPreparedRoute: true)
        await transitionGate.release()
    }

    public func consumeAudioRouteFallbackNotice() -> Bool {
        stateLock.withLock {
            let shouldNotify = pendingFallbackNotice
            pendingFallbackNotice = false
            return shouldNotify
        }
    }

    /// `activeRoute` is the route actually opened; after forcing the device microphone fails and it falls back to the system microphone, it is already `.system`.
    public func isCapturingFromDeviceMicrophone() async -> Bool {
        stateLock.withLock { activeRoute == .uac }
    }

    private func stopActiveCapture(clearPreparedRoute: Bool) async {
        let stopped = stateLock.withLock {
            let route = activeRoute
            activeRoute = nil
            if clearPreparedRoute {
                forcedNextRoute = nil
            }
            return (route, captureSessionID)
        }

        guard let route = stopped.0 else {
            return
        }

        hardwareDebugLog("audio route stop route=\(route.rawValue) clearPreparedRoute=\(clearPreparedRoute)")
        await audioInputSource(for: route).stopCapture()
        publishDiagnostics(phase: .idle, route: nil, sessionID: stopped.1)
    }

    private func resolveRoute(forcedNextRoute: AudioInputRoute?) -> AudioInputRoute {
        if let forcedNextRoute {
            return forcedNextRoute
        }
        if prefersUACProvider(), isUACAvailableProvider() {
            return .uac
        }
        return .system
    }

    private func audioInputSource(for route: AudioInputRoute) -> any AudioInputSource {
        switch route {
        case .uac:
            return uacAudioInputSource
        case .system:
            return systemAudioInputSource
        }
    }

    private func clearFailedRoute(_ route: AudioInputRoute, sessionID: UInt64, error: Error) {
        stateLock.withLock {
            if activeRoute == route {
                activeRoute = nil
            }
        }
        let reason = String(describing: error)
        publishDiagnostics(
            phase: .failed,
            route: route,
            sessionID: sessionID,
            fallbackReason: reason
        )
        logRoute("failed", route: route, sessionID: sessionID, fallbackReason: reason)
    }

    private func publishDiagnostics(
        phase: AudioInputRoutingSnapshot.Phase,
        route: AudioInputRoute?,
        sessionID: UInt64,
        fallbackReason: String? = nil
    ) {
        let snapshot = AudioInputRoutingSnapshot(
            phase: phase,
            route: route,
            sessionID: sessionID,
            deviceUID: route.flatMap(deviceUID(for:)),
            outputSampleRateHz: route == nil ? nil : outputSampleRateProvider(),
            fallbackReason: fallbackReason
        )
        diagnosticsSink(snapshot)
    }

    private func deviceUID(for route: AudioInputRoute) -> String? {
        switch route {
        case .uac: return uacDeviceUIDProvider()
        case .system: return systemDeviceUIDProvider()
        }
    }

    private func logRoute(
        _ event: String,
        route: AudioInputRoute,
        sessionID: UInt64,
        fallbackReason: String? = nil
    ) {
        let uid = deviceUID(for: route) ?? "n/a"
        let reason = fallbackReason ?? "none"
        hardwareDebugLog(
            "audio route \(event) session=\(sessionID) route=\(route.rawValue) " +
            "deviceUID=\(uid) outputRate=\(outputSampleRateProvider()) fallback=\(reason)"
        )
    }

    private func hardwareDebugLog(_ message: String) {
        SlashVibeLog.log(message, category: .hardware)
    }
}
