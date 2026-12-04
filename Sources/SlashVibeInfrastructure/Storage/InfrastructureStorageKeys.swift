/// Infrastructure-owned `UserDefaults` keys: the storage schema of Infrastructure adapters.
///
/// The App layer never reads these names; it calls the adapter APIs (`AccessibilityPermissionManager`,
/// `SlashVibeAuthSession`, `LocalCredentialStore`). App-layer preference keys live in `AppPreferenceKeys`.
public enum InfrastructureStorageKeys {
    public enum Accessibility {
        /// One-time system prompt marker; deleting it makes the onboarding prompt appear again.
        public static let promptRequested = "permissions.accessibility.promptRequested"
    }

    public enum Credentials {
        /// `credentials.<service>.<account>`; the service and account are supplied by the composition root.
        public static func key(service: String, account: String) -> String {
            "credentials.\(service).\(account)"
        }
    }

    public enum AuthProfile {
        public static let username = "slashvibe.auth.username"
        public static let displayName = "slashvibe.auth.displayName"
    }
}
