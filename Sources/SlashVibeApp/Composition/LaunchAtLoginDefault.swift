import Foundation
import SlashVibeInfrastructure

/// Default for launch at login (applied only once).
enum LaunchAtLoginDefault {
    /// Launch at login defaults to on: registered once on the first launch of a production build, after which only the user decides (including turning it off in System Settings).
    /// Development builds do not register automatically, to avoid writing packages in dist/ or DerivedData into login items.
    static func apply(_ loginItem: LoginItemController, defaults: UserDefaults) {
        #if !DEBUG
        guard defaults.bool(forKey: AppPreferenceKeys.LaunchAtLogin.defaultApplied) else { return }
        defaults.set(true, forKey: AppPreferenceKeys.LaunchAtLogin.defaultApplied)
        do {
            try loginItem.setEnabled(true)
        } catch {
            SlashVibeLog.log("launch at login default failed: \(error.localizedDescription)", category: .ui, level: .warning)
        }
        #endif
    }
}
