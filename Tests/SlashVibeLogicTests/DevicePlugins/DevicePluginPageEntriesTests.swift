import Foundation
import SlashVibeDomain
import Testing

@Suite
struct DevicePluginPageEntriesTests {
    private func status(_ id: String, name: String, page: Bool, phase: DevicePluginProcessPhase) -> DevicePluginStatus {
        DevicePluginStatus(
            manifest: try! DevicePluginManifest(
                id: id, displayName: name, entry: "run.sh", version: "1.0.0",
                page: page ? try! DevicePluginPage(title: name, entry: "page/index.html") : nil),
            process: phase)
    }

    @Test
    func onlyEnabledPluginsWithAPageAreEntriesSortedByName() {
        let entries = DevicePluginStatus.pageEntries([
            status("a.todo", name: "To-do", page: true, phase: .disabled),
            status("a.timer", name: "Timer", page: true, phase: .running),
            status("a.noPage", name: "Echo", page: false, phase: .running),
            status("a.board", name: "Board", page: true, phase: .launchFailed),
        ])
        // A failed start still counts as enabled: it stays in the sidebar and the page gives the reason and a retry; disabled plugins do not appear.
        #expect(entries.map(\.manifest.id) == ["a.board", "a.timer"])

        // After enabling the page comes back: the same plugin switching from disabled to starting becomes an entry again.
        var todo = status("a.todo", name: "To-do", page: true, phase: .disabled)
        #expect(DevicePluginStatus.pageEntries([todo]).isEmpty)
        todo.process = .launching
        #expect(DevicePluginStatus.pageEntries([todo]).map(\.manifest.id) == ["a.todo"])
    }
}
