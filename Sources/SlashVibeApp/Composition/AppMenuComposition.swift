import Foundation

enum AppMenuComposition {
    static func configureSystemMenus() {
        UserDefaults.standard.register(defaults: ["NSDisabledDictationMenuItem": true])
    }
}
