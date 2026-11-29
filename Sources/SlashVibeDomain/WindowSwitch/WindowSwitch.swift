import Foundation

public enum WindowSwitchDirection: String, Sendable, Equatable {
    case previous
    case next
}

public enum WindowSwitchOutcome: Sendable, Equatable {
    case switchedWindow
    case switchedApplication
    case unavailable
    case permissionDenied
}

public struct WindowSwitchPreviewItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let processIdentifier: pid_t
    public let bundleIdentifier: String?
    public let appName: String
    public let title: String

    public init(
        id: String,
        processIdentifier: pid_t,
        bundleIdentifier: String?,
        appName: String,
        title: String
    ) {
        self.id = id
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.title = title
    }
}

public protocol WindowSwitchPort: Sendable {
    func switchWindow(direction: WindowSwitchDirection) async -> WindowSwitchOutcome
}

public protocol WindowSwitchPreviewPort: Sendable {
    func showWindowSwitchPreview(items: [WindowSwitchPreviewItem], selectedIndex: Int) async
    func hideWindowSwitchPreview() async
}
