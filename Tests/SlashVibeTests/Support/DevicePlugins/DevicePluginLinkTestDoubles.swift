import Foundation
import SlashVibeDomain

// MARK: - Test doubles for plugin connection and display surface

actor StubLinkServer: DevicePluginLinkServerPort {
    private var startError: DevicePluginLinkServerError?
    private(set) var startCalls = 0
    /// start has succeeded before: after a failure admit never issues an access point.
    private var isListening = false
    /// Access points issued: each launch gets a new token, the address is fixed to the stub port.
    private(set) var admitted: [(pluginID: String, endpoint: DevicePluginLinkEndpoint)] = []
    private(set) var revokedPluginIDs: [String] = []
    private(set) var stopped = false
    /// Plugins that currently have an active connection: sendShutdown reports delivery for them.
    private var liveConnections: Set<String> = []
    private(set) var shutdownRequests: [String] = []
    private var connectionContinuations: [UUID: AsyncStream<DevicePluginConnectionEvent>.Continuation] = [:]
    let controlEvents: AsyncStream<DevicePluginControlEvent>
    let controlContinuation: AsyncStream<DevicePluginControlEvent>.Continuation
    let frameEvents: AsyncStream<DevicePluginFrameEvent>
    let frameContinuation: AsyncStream<DevicePluginFrameEvent>.Continuation
    let micEvents: AsyncStream<DeviceMicCommandEvent>
    let micContinuation: AsyncStream<DeviceMicCommandEvent>.Continuation
    let pageEvents: AsyncStream<DevicePluginPageEvent>
    let pageContinuation: AsyncStream<DevicePluginPageEvent>.Continuation
    let viewEvents: AsyncStream<DevicePluginViewEvent>
    let viewContinuation: AsyncStream<DevicePluginViewEvent>.Continuation
    let speakerPCMEvents: AsyncStream<DevicePluginSpeakerPCMEvent>
    let speakerPCMContinuation: AsyncStream<DevicePluginSpeakerPCMEvent>.Continuation
    private(set) var sentNotices: [(pluginID: String, notice: DevicePluginDisplayNotice)] = []
    private(set) var sentJoystickEvents: [(pluginID: String, event: DevicePluginJoystickEvent)] = []
    private(set) var sentKeyEvents: [(pluginID: String, event: DevicePluginKeyEvent)] = []
    private(set) var sentMicNotices: [(pluginID: String, notice: DeviceMicNotice)] = []
    private(set) var displayAvailableSent: [String] = []
    private(set) var displayAvailableBroadcastCount = 0
    private(set) var violations: [(pluginID: String, message: String)] = []

    init() {
        (controlEvents, controlContinuation) = AsyncStream.makeStream(of: DevicePluginControlEvent.self)
        (frameEvents, frameContinuation) = AsyncStream.makeStream(
            of: DevicePluginFrameEvent.self,
            bufferingPolicy: .bufferingNewest(1))
        (micEvents, micContinuation) = AsyncStream.makeStream(of: DeviceMicCommandEvent.self)
        (pageEvents, pageContinuation) = AsyncStream.makeStream(of: DevicePluginPageEvent.self)
        (viewEvents, viewContinuation) = AsyncStream.makeStream(
            of: DevicePluginViewEvent.self, bufferingPolicy: .bufferingNewest(1))
        (speakerPCMEvents, speakerPCMContinuation) = AsyncStream.makeStream(of: DevicePluginSpeakerPCMEvent.self)
    }

    func setStartError(_ error: DevicePluginLinkServerError?) {
        startError = error
    }

    func start() throws(DevicePluginLinkServerError) -> UInt16 {
        startCalls += 1
        if let startError {
            throw startError
        }
        isListening = true
        return 54321
    }

    func admit(pluginID: String) -> DevicePluginLinkEndpoint? {
        guard isListening else { return nil }
        let endpoint = DevicePluginLinkEndpoint(
            webSocketURL: "ws://127.0.0.1:54321/",
            token: "tok-\(pluginID)-\(admitted.filter { $0.pluginID == pluginID }.count)")
        admitted.append((pluginID, endpoint))
        return endpoint
    }

    func revoke(pluginID: String) {
        revokedPluginIDs.append(pluginID)
    }

    /// The access point most recently issued for this plugin.
    func lastEndpoint(pluginID: String) -> DevicePluginLinkEndpoint? {
        admitted.last(where: { $0.pluginID == pluginID })?.endpoint
    }

    func makeConnectionEventsStream() -> AsyncStream<DevicePluginConnectionEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            connectionContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeConnectionContinuation(id) }
            }
        }
    }

    private func removeConnectionContinuation(_ id: UUID) {
        connectionContinuations.removeValue(forKey: id)
    }

    func stop() {
        stopped = true
        for continuation in connectionContinuations.values {
            continuation.finish()
        }
        connectionContinuations.removeAll()
        controlContinuation.finish()
        frameContinuation.finish()
        pageContinuation.finish()
        viewContinuation.finish()
        speakerPCMContinuation.finish()
    }

    func emit(_ event: DevicePluginConnectionEvent) {
        switch event {
        case .connected(let pluginID): liveConnections.insert(pluginID)
        case .rejected(let pluginID), .closed(let pluginID), .heartbeatTimedOut(let pluginID):
            liveConnections.remove(pluginID)
        case .ready, .protocolError: break
        }
        for continuation in connectionContinuations.values {
            continuation.yield(event)
        }
    }

    /// A plugin with no active connection cannot receive shutdown; those that receive it are wrapped up by the test with emit(.closed).
    func sendShutdown(to pluginID: String) -> Bool {
        shutdownRequests.append(pluginID)
        return liveConnections.contains(pluginID)
    }

    func emitControl(_ event: DevicePluginControlEvent) {
        controlContinuation.yield(event)
    }

    func emitFrame(_ event: DevicePluginFrameEvent) {
        frameContinuation.yield(event)
    }

    func emitMicCommand(_ event: DeviceMicCommandEvent) {
        micContinuation.yield(event)
    }

    func emitPage(_ event: DevicePluginPageEvent) {
        pageContinuation.yield(event)
    }

    func emitView(_ event: DevicePluginViewEvent) {
        viewContinuation.yield(event)
    }

    func emitSpeakerPCM(_ event: DevicePluginSpeakerPCMEvent) {
        speakerPCMContinuation.yield(event)
    }

    /// Page-surface messages and language switching have no assertion surface here: acceptance for the plugin page channel is in the sdk's page examples.
    func sendPageMessage(_ data: PluginValue, to pluginID: String) async {}

    func sendLanguageChanged(_ language: String, to pluginID: String) async {}

    func micNotices(to pluginID: String) -> [DeviceMicNotice] {
        sentMicNotices.filter { $0.pluginID == pluginID }.map(\.notice)
    }

    func notices(to pluginID: String) -> [DevicePluginDisplayNotice] {
        sentNotices.filter { $0.pluginID == pluginID }.map(\.notice)
    }

    func joystickEvents(to pluginID: String) -> [DevicePluginJoystickEvent] {
        sentJoystickEvents.filter { $0.pluginID == pluginID }.map(\.event)
    }

    func keyEvents(to pluginID: String) -> [DevicePluginKeyEvent] {
        sentKeyEvents.filter { $0.pluginID == pluginID }.map(\.event)
    }

    func sendDisplayNotice(_ notice: DevicePluginDisplayNotice, to pluginID: String) {
        sentNotices.append((pluginID, notice))
    }

    func sendJoystickEvent(_ event: DevicePluginJoystickEvent, to pluginID: String) {
        sentJoystickEvents.append((pluginID, event))
    }

    func sendKeyEvent(_ event: DevicePluginKeyEvent, to pluginID: String) {
        sentKeyEvents.append((pluginID, event))
    }

    func sendMicNotice(_ notice: DeviceMicNotice, to pluginID: String) {
        sentMicNotices.append((pluginID, notice))
    }

    func sendDisplayAvailable(to pluginID: String) {
        displayAvailableSent.append(pluginID)
    }

    func sendDisplayAvailableToAll() {
        displayAvailableBroadcastCount += 1
    }

    /// Audio delivery is not asserted here: the subscribe/terminate surface is pinned by the stubs in DeviceMicPluginIngressTests.
    func sendMicAudio(_ pcm: Data, to pluginID: String) async {}

    func closeForProtocolViolation(pluginID: String, message: String) {
        violations.append((pluginID, message))
    }
}

actor StubDisplaySink: DevicePluginDisplaySinkPort {
    private var activationValue: DevicePluginDisplayActivation = .deviceUnavailable
    private(set) var submitted: [(pluginID: String, jpeg: Data)] = []
    private(set) var deactivateCount = 0
    private(set) var activateFPSRequests: [Int] = []
    /// Activation hang gate: a case entering the window holds activate midway and releases it explicitly.
    private var holdsActivation = false
    private var activationGate: CheckedContinuation<Void, Never>?
    private(set) var activationHeldCount = 0
    /// Release hang gate: a case leaving the window holds deactivate midway and releases it explicitly.
    private var holdsDeactivation = false
    private var deactivationGate: CheckedContinuation<Void, Never>?
    private(set) var deactivationHeldCount = 0

    func setActivation(_ activation: DevicePluginDisplayActivation) {
        activationValue = activation
    }

    func holdActivation() {
        holdsActivation = true
    }

    func releaseActivation() {
        holdsActivation = false
        activationGate?.resume()
        activationGate = nil
    }

    func holdDeactivation() {
        holdsDeactivation = true
    }

    func releaseDeactivation() {
        holdsDeactivation = false
        deactivationGate?.resume()
        deactivationGate = nil
    }

    func activate(fps: Int) async -> DevicePluginDisplayActivation {
        activateFPSRequests.append(fps)
        if holdsActivation {
            activationHeldCount += 1
            await withCheckedContinuation { activationGate = $0 }
        }
        return activationValue
    }

    func deactivate() async {
        deactivateCount += 1
        if holdsDeactivation {
            deactivationHeldCount += 1
            await withCheckedContinuation { deactivationGate = $0 }
        }
    }

    func submitFrame(jpeg: Data, from pluginID: String) {
        submitted.append((pluginID, jpeg))
    }
}

actor StubSpeakerSink: DevicePluginSpeakerSinkPort {
    private(set) var submitted: [Data] = []
    private(set) var stopCount = 0
    /// Speaker stop gate: a case in the handover window holds stopSpeaker midway and releases it explicitly.
    private var holdsStop = false
    private var stopGate: CheckedContinuation<Void, Never>?
    private(set) var stopHeldCount = 0

    func submitSpeakerPCM(_ pcm: Data) {
        submitted.append(pcm)
    }

    func holdStop() {
        holdsStop = true
    }

    func releaseStop() {
        holdsStop = false
        stopGate?.resume()
        stopGate = nil
    }

    func stopSpeaker() async {
        stopCount += 1
        if holdsStop {
            stopHeldCount += 1
            await withCheckedContinuation { stopGate = $0 }
        }
    }
}

