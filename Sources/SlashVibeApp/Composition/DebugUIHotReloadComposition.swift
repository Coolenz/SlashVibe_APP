#if DEBUG
import Foundation

@MainActor
enum DebugUIHotReloadComposition {
    static func start() {
        DebugUIHotReload.shared.startIfEnabled(defaults: AppPreferenceStore.current)
    }
}
#endif
