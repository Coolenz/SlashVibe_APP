import Foundation

@MainActor
enum RuntimeBootstrap {
    static func start(
        launchRole: AppLaunchRole,
        startScreen: () -> Void
    ) {
        guard launchRole.startsDeviceHardware else { return }
        startScreen()
    }
}
