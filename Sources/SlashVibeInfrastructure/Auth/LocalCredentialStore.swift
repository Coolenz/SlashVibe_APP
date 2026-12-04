import Foundation
import SlashVibeDeviceProtocols

public enum LocalCredentialStoreError: LocalizedError {
    case missingValue

    public var errorDescription: String? {
        switch self {
        case .missingValue:
            return "No credential is currently stored locally."
        }
    }
}

/// UserDefaults-backed string credential store (one instance each for access token / refresh token).
public final class LocalCredentialStore: @unchecked Sendable {
    public let service: String
    public let account: String
    public let defaults: UserDefaults

    public init(
        service: String = "com.slashvibe.desktop",
        account: String = "slashvibe-access-token",
        defaults: UserDefaults
    ) {
        self.service = service
        self.account = account
        self.defaults = defaults
    }

    public var isAvailable: Bool {
        guard let value = defaults.string(forKey: storageKey) else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func load() throws -> String {
        guard let value = defaults.string(forKey: storageKey) else {
            throw LocalCredentialStoreError.missingValue
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LocalCredentialStoreError.missingValue
        }
        return trimmed
    }

    public func save(_ value: String) {
        defaults.set(value, forKey: storageKey)
    }

    public func delete() {
        defaults.removeObject(forKey: storageKey)
    }

    private var storageKey: String {
        InfrastructureStorageKeys.Credentials.key(service: service, account: account)
    }
}
