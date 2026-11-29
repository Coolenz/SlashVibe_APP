import SwiftUI
import SlashVibeDeviceProtocols

#if DEBUG
import Combine
import Darwin
import SlashVibeInfrastructure

/// Presentation-only invalidation. Does not recreate coordinators, change view identity,
/// write the running app bundle, restart the process, or touch TCC.
@MainActor
final class DebugUIHotReload: ObservableObject {
    static let shared = DebugUIHotReload()
    @Published private(set) var revision = 0
    private var injection: AnyCancellable?
    private var started = false

    private init() {
        injection = NotificationCenter.default.publisher(for: Notification.Name("INJECTION_BUNDLE_NOTIFICATION"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.revision += 1
                SlashVibeLog.log("Debug UI hot reload applied revision=\(self?.revision ?? 0)", category: .ui)
            }
    }

    func startIfEnabled(defaults: UserDefaults) {
        guard !started else { return }
        let environment = ProcessInfo.processInfo.environment
        let preference = AppPreferenceKeys.Debug.uiHotReloadEnvironment
        let keys = ["INJECTION_DIRECTORIES", "INJECTION_DERIVED_DATA", "INJECTION_PROJECT_ROOT", "INJECTION_STANDALONE"]
        if environment["SLASHVIBE_UI_HOT_RELOAD"] == "0" { return }
        if environment["SLASHVIBE_UI_HOT_RELOAD"] == "1" {
            defaults.set(Dictionary(uniqueKeysWithValues: keys.compactMap { key in environment[key].map { (key, $0) } }), forKey: preference)
        }
        guard let saved = defaults.dictionary(forKey: preference) as? [String: String], !saved.isEmpty else { return }
        for (key, value) in saved where environment[key] == nil { setenv(key, value, 0) }
        setenv("SLASHVIBE_UI_HOT_RELOAD", "1", 0)
        setbuf(stdout, nil)
        let path = "/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle"
        guard let bundle = Bundle(path: path), bundle.load() else {
            preconditionFailure("Debug UI hot reload cannot load \(path). See docs/modules/SlashVibeApp/debug-ui-hot-reload.md")
        }
        started = true
        NSLog("Debug UI hot reload enabled pid=%d", ProcessInfo.processInfo.processIdentifier)
        SlashVibeLog.log("Debug UI hot reload enabled pid=\(ProcessInfo.processInfo.processIdentifier)", category: .ui)
    }

    static var relaunchArguments: [String] {
        ["SLASHVIBE_UI_HOT_RELOAD", "INJECTION_DIRECTORIES", "INJECTION_DERIVED_DATA", "INJECTION_STANDALONE", "INJECTION_PROJECT_ROOT"]
            .flatMap { key in
                ProcessInfo.processInfo.environment[key].map { ["--env", "\(key)=\($0)"] } ?? []
            }
    }
}

@MainActor
@propertyWrapper
struct ObserveDebugUIHotReload: DynamicProperty {
    @ObservedObject private var observer = DebugUIHotReload.shared
    var wrappedValue: Int { observer.revision }
}
#else
/// No observer, injection library, watcher, or runtime code in Release.
@propertyWrapper
struct ObserveDebugUIHotReload {
    var wrappedValue: Int { 0 }
}
#endif

extension View {
    @ViewBuilder
    func debugUIHotReloadable() -> some View {
        #if DEBUG
        AnyView(self)
        #else
        self
        #endif
    }
}
