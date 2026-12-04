import Foundation

/// Rendering port for component-tree device UI: draws the plugin's component tree into the JPEG required by the display session (drawn in logical landscape and then
/// pre-rotated to the frame size). The implementation is in the App layer (native drawing); returns nil when it cannot draw.
public protocol DevicePluginViewRenderer: Sendable {
    func renderFrame(_ view: DevicePluginView, packageRoot: URL,
                     parameters: DevicePluginDisplayParameters) async -> Data?
}
