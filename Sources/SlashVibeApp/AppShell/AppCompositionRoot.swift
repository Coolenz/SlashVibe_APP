import Combine
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

@MainActor
final class AppCompositionRoot: ObservableObject {
    let dependencies: AppDependencies

    var appServices: AppServices { dependencies.appServices }
    var coordinator: VoiceSessionCoordinator { dependencies.coordinator }
    var displayCoordinator: DisplayCoordinator { dependencies.displayCoordinator }
    var applicationShell: ApplicationShell { dependencies.applicationShell }

    init(launchRole: AppLaunchRole) {
        precondition(
            launchRole == .production,
            "The XCTest host must remain inert; construct test doubles explicitly instead of AppCompositionRoot"
        )
        self.dependencies = AppDependencies(launchRole: launchRole)
    }
}
