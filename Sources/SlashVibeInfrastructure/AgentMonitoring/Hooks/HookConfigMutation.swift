import Foundation

/// Output of the install/uninstall pure functions.
public struct HookConfigMutation: Sendable, Equatable {
    /// nil = the file should be deleted (content empty); otherwise the new bytes written to disk.
    public let contents: Data?
    /// Whether the content changed (used to decide whether to actually write to disk).
    public let changed: Bool
    /// After install: whether the managed hooks are in place; after uninstall: whether managed hooks remain.
    public let managedHooksPresent: Bool

    public init(contents: Data?, changed: Bool, managedHooksPresent: Bool) {
        self.contents = contents
        self.changed = changed
        self.managedHooksPresent = managedHooksPresent
    }
}
