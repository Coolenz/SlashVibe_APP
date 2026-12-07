import Foundation

enum AppMenuComposition {
    static func configureSystemMenus() {
        AppPreferenceStore.current.register(defaults: ["NSDisabledDictationMenuItem": true])
    }
}
