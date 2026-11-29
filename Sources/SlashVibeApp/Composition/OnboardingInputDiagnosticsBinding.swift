import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// IPC-side wiring of the tutorial input diagnostics: the cross-thread surface of the former in-process `transport.setInputDiagnosticsHandler`
/// — subscribes to the client's inputDiagnostics stream and drives the tutorial diagnostics application.
@MainActor
final class OnboardingInputDiagnosticsBinding {
    private var task: Task<Void, Never>?

    func start(
        inputDiagnostics: AsyncStream<ScreenDebugInputDiagnosticsObservation>,
        display: DisplayCoordinator
    ) {
        stop()
        task = Task { [weak display] in
            for await observation in inputDiagnostics {
                guard !Task.isCancelled else { return }
                display?.applyTutorialInputDiagnostics(
                    observation.diagnostics,
                    transportBindingGeneration: observation.bindingGeneration
                )
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
