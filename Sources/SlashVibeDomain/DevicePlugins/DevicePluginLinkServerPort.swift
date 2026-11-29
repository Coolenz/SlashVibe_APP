import Foundation

/// Plugin connection events. rejected = hello validation failed (token/version); closed is sent only on a real disconnect
/// -- a new connection of the same plugin supersedes the old one, and closing the old one does not send closed. connected is sent when the
/// handshake passes; ready is sent when the plugin sends ready (once per connection); heartbeatTimedOut is sent
/// when the plugin does not reply pong within the deadline, and the disposition of the process belongs to process management.
public enum DevicePluginConnectionEvent: Sendable, Equatable {
    case connected(pluginID: String)
    case ready(pluginID: String)
    case rejected(pluginID: String)
    case closed(pluginID: String)
    case heartbeatTimedOut(pluginID: String)
    /// The plugin violated the protocol or sent an unusable payload (handshake version mismatch, protocol violation disconnect, component tree rejected):
    /// detail is the raw text for the plugin author. Whether the connection is dropped is expressed separately by closed.
    case protocolError(pluginID: String, detail: String)
}

/// Plugin control messages after the handshake (plugin-link-v1 "Activation and lifecycle"); timing/value violations such as an out-of-range fps
/// do not emerge from this event -- the coordinator judges them and goes through closeForProtocolViolation.
public enum DevicePluginControlEvent: Sendable, Equatable {
    case displayStartRequested(pluginID: String, fps: Int?)
    case displayStopRequested(pluginID: String)
}

/// Plugin pixel frame after the handshake (JPEG payload of binary op `0x01`). A frame is a one-off snapshot of the current image:
/// the event stream keeps only the latest frame with bufferingNewest(1), stale ones are dropped and not retransmitted.
public struct DevicePluginFrameEvent: Sendable, Equatable {
    public let pluginID: String
    public let jpeg: Data

    public init(pluginID: String, jpeg: Data) {
        self.pluginID = pluginID
        self.jpeg = jpeg
    }
}

/// Plugin speaker PCM after the handshake (binary op `0x03`, chunks of arbitrary length). An ordered stream that neither drops nor merges:
/// the event stream buffers in order, and the holder ruling is in the on-screen coordinator (non-holders are silently dropped).
public struct DevicePluginSpeakerPCMEvent: Sendable, Equatable {
    public let pluginID: String
    public let pcm: Data

    public init(pluginID: String, pcm: Data) {
        self.pluginID = pluginID
        self.pcm = pcm
    }
}

/// Plugin page surface messages after the handshake (plugin-link-v1 "In-App pages").
public enum DevicePluginPageEvent: Sendable, Equatable {
    case pagePost(pluginID: String, data: PluginValue)
    case badge(pluginID: String, text: String?)
}

/// Component-tree device UI after the handshake (`displayView`): Infrastructure decodes the component tree, and holder
/// ruling and rendering are in the coordinator. A tree that cannot be decoded produces no event, and the server disconnects directly as a protocol violation.
public struct DevicePluginViewEvent: Sendable, Equatable {
    public let pluginID: String
    public let view: DevicePluginView

    public init(pluginID: String, view: DevicePluginView) {
        self.pluginID = pluginID
        self.view = view
    }
}

public enum DevicePluginLinkServerError: Error, Sendable, Equatable {
    case listenFailed(String)
}

/// First half of the plugin connection access point: address and token are issued by the connection server, the config path is
/// provided by assets and config; the two halves are combined at launch into `PluginLinkAccessPoint` and injected into the plugin process.
public struct DevicePluginLinkEndpoint: Sendable, Equatable {
    public let webSocketURL: String
    public let token: String

    public init(webSocketURL: String, token: String) {
        self.webSocketURL = webSocketURL
        self.token = token
    }
}

/// PluginLink server port: binds 127.0.0.1 with a system-assigned port (ADR 0007 decision 1).
/// Tokens are minted per plugin at admit time, per run and not persisted; revoke invalidates the token and disconnects the plugin's
/// active connections. For handshake validation details see docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md.
public protocol DevicePluginLinkServerPort: Sendable {
    /// Returns the actual bound port.
    func start() async throws(DevicePluginLinkServerError) -> UInt16
    /// Issues an access point (address and token) for one launch. Returns nil when the server is not up -- that launch is treated as
    /// a failure (the connection server did not start, the plugin cannot attach).
    func admit(pluginID: String) async -> DevicePluginLinkEndpoint?
    /// Invalidates the token and disconnects the plugin's active connections: after uninstall and replacement the old connection must not keep holding a session.
    func revoke(pluginID: String) async
    func stop() async
    /// Connection event subscription stream: each call returns an independently buffered stream -- orchestration, on-screen and microphone attachment
    /// each subscribe to their own; multiple consumers must not iterate the same stream.
    func makeConnectionEventsStream() async -> AsyncStream<DevicePluginConnectionEvent>
    var controlEvents: AsyncStream<DevicePluginControlEvent> { get }
    var frameEvents: AsyncStream<DevicePluginFrameEvent> { get }
    /// Plugin speaker PCM after the handshake (binary op `0x03`); an ordered stream, handed to the speaker exit after the on-screen coordinator
    /// rules on the holder.
    var speakerPCMEvents: AsyncStream<DevicePluginSpeakerPCMEvent> { get }
    /// Plugin page surface messages (data sent to the page, sidebar badge).
    var pageEvents: AsyncStream<DevicePluginPageEvent> { get }
    /// Component-tree device UI; belongs to the same display session as frameEvents, latest-wins.
    var viewEvents: AsyncStream<DevicePluginViewEvent> { get }
    /// Host → plugin: a message sent by the plugin page.
    func sendPageMessage(_ data: PluginValue, to pluginID: String) async
    /// Host → plugin: the App UI language changed. The recipient is picked by the coordinator by whether the manifest declares a page.
    func sendLanguageChanged(_ language: String, to pluginID: String) async
    /// Plugin microphone subscription control events (plugin-link-v1 "Audio channel"); the server only forwards
    /// and does not rule, the subscription source of truth is in the host admission coordinator.
    var micEvents: AsyncStream<DeviceMicCommandEvent> { get }
    /// Display surface notices from host → plugin; the wire mapping is at the implementer (Infrastructure) boundary.
    func sendDisplayNotice(_ notice: DevicePluginDisplayNotice, to pluginID: String) async
    /// Host → plugin: the display surface has just become available to this plugin (real device ready or selected for preview; on a simulated device also when the channel switches to the plugin),
    /// on receipt it may (re)displayStart; does not change existing occupancy state. The wire mapping is likewise at the implementer boundary.
    func sendDisplayAvailable(to pluginID: String) async
    /// The same message is sent to every plugin that currently has an active connection.
    func sendDisplayAvailableToAll() async
    /// Joystick input event from host → plugin (plugin-link-v1 "Input event channel");
    /// the wire mapping is likewise at the implementer boundary.
    func sendJoystickEvent(_ event: DevicePluginJoystickEvent, to pluginID: String) async
    /// KEY1–3 key events from host → plugin (same as above).
    func sendKeyEvent(_ event: DevicePluginKeyEvent, to pluginID: String) async
    /// Microphone subscription notices from host → plugin; the wire mapping is likewise at the implementer boundary.
    func sendMicNotice(_ notice: DeviceMicNotice, to pluginID: String) async
    /// First stage of stopping (plugin-process-lifecycle "Stop semantics"): sends `shutdown` over the plugin's active connection,
    /// and the plugin cleans up and exits on its own. Returns false = no active connection right now, the caller
    /// escalates directly to signals. After sending, anything arriving on this connection is discarded and the heartbeat stops.
    func sendShutdown(to pluginID: String) async -> Bool
    /// Host → plugin audio frame (binary op `0x02`, linear16 PCM). Returns on submit without waiting for the
    /// write: the implementer keeps at most 1 frame in flight + 1 latest candidate per connection, and a slow-reading connection
    /// drops only its own stale frames -- continuous submission by the caller is not held up by any connection.
    func sendMicAudio(_ pcm: Data, to pluginID: String) async
    /// Protocol violation judged by the coordinator: the implementer sends an invalidMessage error and disconnects.
    func closeForProtocolViolation(pluginID: String, message: String) async
}
