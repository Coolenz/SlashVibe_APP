import Combine
import Foundation

/// Reading, writing and watching `keymap.json`. For the implementation see Infrastructure `FileKeymapStore`.
public protocol KeymapFileStore: AnyObject, Sendable {
    var fileURL: URL { get }
    /// Returns nil if the file does not exist.
    func read() throws -> Data?
    func write(_ data: Data) throws
    /// Callback when the file is changed, replaced or deleted outside the App (possibly on any thread, possibly fired repeatedly).
    func startWatching(_ onChange: @escaping @Sendable () -> Void)
    func stopWatching()
}

public struct KeymapSnapshot: Equatable, Sendable {
    public var document: KeymapDocument
    /// Failed to write the file (permissions, disk); does not affect key presses, only prompts in the settings page.
    public var ioError: String?
    /// The file exists but cannot be read (permissions, corruption): key presses use the default mapping and the UI is not allowed to edit, to avoid overwriting the original file.
    public var readError: String?

    public var keymap: Keymap { document.keymap }
    public var issues: [KeymapIssue] { document.issues }
    public var problem: KeymapFileProblem? { document.problem }

    public init(document: KeymapDocument = KeymapDocument(), ioError: String? = nil, readError: String? = nil) {
        self.document = document
        self.ioError = ioError
        self.readError = readError
    }
}

/// Runtime source of truth for the key mapping: the settings page and device input both read it. UI change → write file; file changed → re-read and publish once.
@MainActor
public final class KeymapCoordinator: ObservableObject {
    @Published public private(set) var snapshot = KeymapSnapshot()

    private let store: any KeymapFileStore
    private let log: @Sendable (String) -> Void

    public init(store: any KeymapFileStore, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.store = store
        self.log = log
    }

    public var fileURL: URL { store.fileURL }

    public func start() {
        reload()
        store.startWatching { [weak self] in
            Task { @MainActor in self?.reload() }
        }
    }

    public func stop() {
        store.stopWatching()
    }

    public func reload() {
        let next: KeymapSnapshot
        do {
            next = KeymapSnapshot(document: KeymapFileCodec.decode(try store.read()))
        } catch {
            log("keymap read failed: \(error)")
            next = KeymapSnapshot(document: KeymapDocument(), readError: String(describing: error))
        }
        if let problem = next.problem { log("keymap file unusable, using defaults: \(problem)") }
        if !next.issues.isEmpty { log("keymap file has \(next.issues.count) skipped rule(s)") }
        if next != snapshot { snapshot = next }
    }

    /// When the file as a whole cannot be read, do not write from the UI, to avoid overwriting a file the user has not finished editing; "Restore Default Settings" is the exception.
    public var canEdit: Bool { snapshot.problem == nil && snapshot.readError == nil }

    public func set(_ action: KeymapAction, for trigger: KeymapTrigger, app: String?) {
        guard canEdit else { return }
        var keymap = snapshot.keymap
        keymap.set(action, for: trigger, app: app)
        commit(snapshot.document.replacingBindings(with: keymap))
    }

    /// Choose an action in the UI: when overriding a default position, the displaced core action is automatically moved to an empty slot. Returns the position it was moved to.
    @discardableResult
    public func place(_ action: KeymapAction, at trigger: KeymapTrigger, app: String?) -> KeymapTrigger? {
        guard canEdit else { return nil }
        var keymap = snapshot.keymap
        let slot = keymap.place(action, at: trigger, app: app)
        commit(snapshot.document.replacingBindings(with: keymap))
        return slot
    }

    public func restore(_ trigger: KeymapTrigger, app: String?) {
        guard canEdit else { return }
        var keymap = snapshot.keymap
        keymap.restore(trigger, app: app)
        commit(snapshot.document.replacingBindings(with: keymap))
    }

    public func removeCombo(_ trigger: KeymapTrigger) {
        guard canEdit else { return }
        var keymap = snapshot.keymap
        keymap.removeCombo(trigger)
        commit(snapshot.document.replacingBindings(with: keymap))
    }

    public func removeApp(_ app: String) {
        guard canEdit else { return }
        var keymap = snapshot.keymap
        keymap.removeApp(app)
        commit(snapshot.document.replacingBindings(with: keymap))
    }

    /// Restore default = clear the file.
    public func restoreDefaults() {
        commit(KeymapDocument())
    }

    /// Import: validate that it can be read before replacing; if unreadable, leave the existing file untouched and return the reason.
    public func importFile(_ data: Data) -> KeymapFileProblem? {
        let document = KeymapFileCodec.decode(data)
        if let problem = document.problem { return problem }
        commit(document)
        return nil
    }

    public func exportData() -> Data {
        KeymapFileCodec.encode(snapshot.document.problem == nil ? snapshot.document : KeymapDocument())
    }

    private func commit(_ document: KeymapDocument) {
        do {
            try store.write(KeymapFileCodec.encode(document))
            snapshot = KeymapSnapshot(document: KeymapFileCodec.decode(KeymapFileCodec.encode(document)))
        } catch {
            log("keymap write failed: \(error)")
            var next = snapshot
            next.ioError = String(describing: error)
            snapshot = next
        }
    }
}
