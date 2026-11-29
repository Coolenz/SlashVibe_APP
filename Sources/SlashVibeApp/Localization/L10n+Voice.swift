import Foundation
import SlashVibeDomain

extension L10n {
    /// Typed constants for `Voice` catalog message keys (resolved strictly via `L10n.resolve`).
    enum Voice {
        static var ready: UserFacingMessage { .key("ready") }
        static var credentialInvalid: UserFacingMessage { .key("credential.invalid") }
        static var credentialSaved: UserFacingMessage { .key("credential.saved") }
        static var credentialRemoved: UserFacingMessage { .key("credential.removed") }
        static var microphonePermissionRequired: UserFacingMessage { .key("microphonePermissionRequired") }
        static var silentInput: UserFacingMessage { .key("silentInput") }
    }
}
