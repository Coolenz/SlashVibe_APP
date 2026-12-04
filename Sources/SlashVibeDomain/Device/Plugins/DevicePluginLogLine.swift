/// Plugin log line: process output captured by the host is carried line by line, stderr is marked separately (the viewer colors by it).
/// Line content keeps the plugin output as-is, with no timestamp or level prefix -- the timeline of host-side lifecycle events
/// is in the unified log (devicePlugin category); the two channels are not mixed.
public struct DevicePluginLogLine: Sendable, Equatable {
    public let text: String
    public let isError: Bool

    public init(text: String, isError: Bool) {
        self.text = text
        self.isError = isError
    }
}
