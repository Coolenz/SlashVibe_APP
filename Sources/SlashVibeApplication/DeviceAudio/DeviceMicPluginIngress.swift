import Foundation
import SlashVibeDomain

/// Plugin ingress for the microphone: translates subscription control on a connection into admission calls, and translates admission terminations back into
/// connection notifications (plugin-link-v1 "audio channel", ADR 0008 decision 4). The subscription source of truth is in
/// `DeviceMicAccessCoordinator` — this type only translates: when authorization is missing or the source is unavailable it replies with a business rejection
/// (the connection stays, and the plugin can retry), voluntary unsubscription is removed silently; when a connection closes, that plugin's listener is removed,
/// without depending on process events.
public actor DeviceMicPluginIngress {
    private let linkServer: any DevicePluginLinkServerPort
    private let micAccess: DeviceMicAccessCoordinator
    /// Whether the device microphone is available (injected via closure): the real device's UAC microphone is in the loop, or the simulated device is the current endpoint and an input device is selected.
    private let isDeviceMicrophoneAvailable: @Sendable () async -> Bool
    /// Whether the Mac has a default input device (injected via closure).
    private let isSystemInputAvailable: @Sendable () -> Bool
    /// Whether the host holds microphone authorization (injected via closure); both sources require authorization.
    private let isMicrophonePermissionGranted: @Sendable () -> Bool
    private let logHandler: @Sendable (String, LogLevel) -> Void

    private var tasks: [Task<Void, Never>] = []
    private var started = false

    public init(
        linkServer: any DevicePluginLinkServerPort,
        micAccess: DeviceMicAccessCoordinator,
        isDeviceMicrophoneAvailable: @escaping @Sendable () async -> Bool,
        isSystemInputAvailable: @escaping @Sendable () -> Bool,
        isMicrophonePermissionGranted: @escaping @Sendable () -> Bool,
        logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.linkServer = linkServer
        self.micAccess = micAccess
        self.isDeviceMicrophoneAvailable = isDeviceMicrophoneAvailable
        self.isSystemInputAvailable = isSystemInputAvailable
        self.isMicrophonePermissionGranted = isMicrophonePermissionGranted
        self.logHandler = logHandler
    }

    /// Start consuming subscription control and connection events (once at host startup).
    public func start() async {
        guard !started else { return }
        started = true
        consumeMicCommands()
        consumeTerminations()
        await consumeConnectionEvents()
    }

    public func stop() async {
        for task in tasks {
            task.cancel()
        }
        tasks.removeAll()
    }

    /// Device unavailable: cancel plugins' subscriptions to the device microphone, and notify each plugin via the termination path.
    public func handleDeviceUnavailable() async {
        await micAccess.endAll(origin: .deviceMic, reason: .deviceUnavailable)
    }

    private func consumeMicCommands() {
        let linkServer = self.linkServer
        tasks.append(Task { [weak self] in
            for await event in linkServer.micEvents {
                await self?.handleMicCommand(event)
            }
        })
    }

    private func consumeTerminations() {
        tasks.append(Task { [weak self] in
            guard let self else { return }
            let terminations = await self.micAccess.makeTerminationStream()
            for await termination in terminations {
                await linkServer.sendMicNotice(.stopped(termination.reason), to: termination.pluginID)
            }
        })
    }

    /// A connection truly disconnects (superseding an old connection does not trigger this): the subscription is removed silently along with the subscriber exiting.
    private func consumeConnectionEvents() async {
        let stream = await linkServer.makeConnectionEventsStream()
        tasks.append(Task { [weak self] in
            for await event in stream {
                guard case .closed(let pluginID) = event else { continue }
                await self?.micAccess.unsubscribe(pluginID)
            }
        })
    }

    private func handleMicCommand(_ event: DeviceMicCommandEvent) async {
        switch event {
        case .subscribeRequested(let pluginID, let origin):
            if let reason = await denialReason(for: origin) {
                logHandler(
                    "plugin.mic denied id=\(pluginID) origin=\(origin.rawValue) reason=\(reason.rawValue)",
                    .warning)
                await linkServer.sendMicNotice(.denied(reason), to: pluginID)
                return
            }
            await micAccess.subscribe(pluginID, origin: origin)
            await linkServer.sendMicNotice(.subscribed(format: .linear16Mono16k, origin: origin), to: pluginID)
        case .unsubscribeRequested(let pluginID):
            await micAccess.unsubscribe(pluginID)
        }
    }

    /// Authorization first, then source availability.
    private func denialReason(for origin: DeviceMicOrigin) async -> DeviceMicReason? {
        guard isMicrophonePermissionGranted() else { return .permissionDenied }
        let isAvailable: Bool
        switch origin {
        case .deviceMic: isAvailable = await isDeviceMicrophoneAvailable()
        case .systemMic: isAvailable = isSystemInputAvailable()
        }
        return isAvailable ? nil : origin.unavailableReason
    }
}
