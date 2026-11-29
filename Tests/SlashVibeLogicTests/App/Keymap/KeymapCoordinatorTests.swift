import Foundation
import Testing
@testable import SlashVibeApplication

private final class MemoryKeymapStore: KeymapFileStore, @unchecked Sendable {
    let fileURL = URL(fileURLWithPath: "/tmp/keymap.json")
    var data: Data?
    var writes = 0
    var onChange: (@Sendable () -> Void)?

    init(_ text: String? = nil) { data = text.map { Data($0.utf8) } }

    func read() throws -> Data? { data }
    func write(_ data: Data) throws { self.data = data; writes += 1 }
    func startWatching(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    func stopWatching() { onChange = nil }

    /// Simulates the user changing the file outside the app.
    func externalEdit(_ text: String) { data = Data(text.utf8) }
}

@Suite
@MainActor
struct KeymapCoordinatorTests {
    @Test
    func editingWritesOnlyChangesToTheFile() throws {
        let store = MemoryKeymapStore()
        let coordinator = KeymapCoordinator(store: store)
        coordinator.start()
        coordinator.set(.builtin(.windowNext), for: .single(.key2, .double), app: nil)
        let written = KeymapFileCodec.decode(store.data)
        #expect(written.keymap.bindings == [KeymapBinding(trigger: .single(.key2, .double), action: .builtin(.windowNext))])
        #expect(coordinator.snapshot.keymap == written.keymap)

        coordinator.set(.none, for: .single(.key2, .double), app: nil)
        #expect(KeymapFileCodec.decode(store.data).keymap.bindings.isEmpty)
    }

    @Test
    func externalEditIsPickedUpOnReload() {
        let store = MemoryKeymapStore()
        let coordinator = KeymapCoordinator(store: store)
        coordinator.start()
        store.externalEdit(#"{"version":1,"bindings":[{"key":"KEY3+KEY1","action":"slashvibe.open"}]}"#)
        coordinator.reload()
        #expect(coordinator.snapshot.keymap.action(for: .combo(held: .key3, pressed: .key1, press: .tap), app: nil) == .builtin(.openSlashVibe))
    }

    @Test
    func brokenFileUsesDefaultsAndIsNotOverwrittenByEdits() {
        let broken = #"{"bindings":[ {"key":"KEY2", }"#
        let store = MemoryKeymapStore(broken)
        let coordinator = KeymapCoordinator(store: store)
        coordinator.start()
        #expect(coordinator.snapshot.problem != nil)
        #expect(coordinator.snapshot.keymap == Keymap())
        #expect(!coordinator.canEdit)
        coordinator.set(.builtin(.windowNext), for: .single(.key2, .double), app: nil)
        #expect(store.writes == 0)
        #expect(store.data == Data(broken.utf8))

        coordinator.restoreDefaults()
        #expect(store.writes == 1)
        #expect(coordinator.snapshot.problem == nil)
        #expect(KeymapFileCodec.decode(store.data) == KeymapDocument())
    }

    @Test
    func importRejectsUnreadableFilesWithoutTouchingTheCurrentOne() {
        let store = MemoryKeymapStore(#"{"bindings":[{"key":"KEY2","press":"double","action":"window.next"}]}"#)
        let coordinator = KeymapCoordinator(store: store)
        coordinator.start()
        let before = store.data
        guard case .malformedJSON = coordinator.importFile(Data("not json".utf8)) else {
            Issue.record("expected malformed JSON")
            return
        }
        #expect(store.data == before)
        #expect(coordinator.importFile(Data(#"{"bindings":[{"key":"KEY3+KEY2","action":"slashvibe.open"}]}"#.utf8)) == nil)
        #expect(coordinator.snapshot.keymap.action(for: .combo(held: .key3, pressed: .key2, press: .tap), app: nil) == .builtin(.openSlashVibe))
        #expect(coordinator.snapshot.keymap.action(for: .single(.key2, .double), app: nil) == .none)
    }
}
