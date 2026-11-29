import Foundation
import SlashVibeDeviceProtocols

/// Pure in-memory UserDefaults test double: zero disk writes, zero cfprefsd interaction.
///
/// Why not `UserDefaults(suiteName:)` + removePersistentDomain: that combination was observed not to
/// guarantee a clean slate -- removePersistentDomain only clears keys and values without deleting the plist file, and while the test process is alive
/// cfprefsd lazily flushes its cache back to disk, so the file "resurrects" after unlink, piling up garbage over time.
/// UserDefaults officially supports subclassing; after overriding the read/write primitives all typed access goes through the in-memory dictionary.
final class VolatileDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    override init?(suiteName: String?) {
        super.init(suiteName: nil)
    }

    // MARK: - Read/write primitives (the minimal set a subclass must override)

    override func object(forKey key: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    override func set(_ value: Any?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = value
    }

    override func removeObject(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }

    override func dictionaryRepresentation() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    // MARK: - Explicit typed access, ensuring the superclass CFPreferences path is not used

    override func string(forKey key: String) -> String? {
        object(forKey: key) as? String
    }

    override func data(forKey key: String) -> Data? {
        object(forKey: key) as? Data
    }

    override func bool(forKey key: String) -> Bool {
        object(forKey: key) as? Bool ?? false
    }

    override func integer(forKey key: String) -> Int {
        object(forKey: key) as? Int ?? 0
    }

    override func double(forKey key: String) -> Double {
        object(forKey: key) as? Double ?? 0
    }

    override func set(_ value: Bool, forKey key: String) {
        set(value as Any?, forKey: key)
    }

    override func set(_ value: Int, forKey key: String) {
        set(value as Any?, forKey: key)
    }

    override func set(_ value: Double, forKey key: String) {
        set(value as Any?, forKey: key)
    }

    // MARK: - All persistence-related APIs become no-ops (this double never writes to disk)

    override func synchronize() -> Bool {
        true
    }

    override func removePersistentDomain(forName domainName: String) {}
}

/// Temporary defaults dedicated to tests. The test process's TEST_HOST is the App itself, and `UserDefaults.standard`
/// is the real App preferences domain; no test may pass `.standard` into the object under test
/// (check-layer-boundaries.sh guards only Sources/, the test side relies on this utility for unified isolation).
func makeEphemeralDefaults(
    _ label: String = "EphemeralDefaults"
) -> (defaults: UserDefaults, cleanup: () -> Void) {
    let defaults = VolatileDefaults(suiteName: nil)!
    return (
        defaults,
        { [weak defaults] in defaults?.removeAll() }
    )
}

private extension VolatileDefaults {
    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }
}
