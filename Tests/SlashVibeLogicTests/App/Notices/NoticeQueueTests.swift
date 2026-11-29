import Testing
import SlashVibeApplication

@Suite
struct NoticeQueueTests {
    typealias Queue = NoticeQueue<String>

    private func notice(_ key: String, page: String = "plugins", group: String? = nil,
                        dropsWhenHidden: Bool = false) -> Queue.Notice {
        Queue.Notice(key: key, group: group, sourcePage: page, dropsWhenHidden: dropsWhenHidden, content: key)
    }

    private func shownKeys(_ queue: Queue) -> [[String]] {
        queue.shownEntries.map { $0.notices.map(\.key) }
    }

    @Test
    func sameProblemShowsOnceUntilResolved() {
        var queue = Queue()
        queue.post(notice("a"), windowVisible: true, visiblePage: "home")
        queue.dismiss(queue.entries[0].id)
        #expect(queue.post(notice("a"), windowVisible: true, visiblePage: "home") == false)
        #expect(queue.entries.isEmpty)

        #expect(queue.resolve("a") == true)
        queue.post(notice("a"), windowVisible: true, visiblePage: "home")
        #expect(shownKeys(queue) == [["a"]])
    }

    @Test
    func problemFromThePageOnScreenIsNotShownNowOrLater() {
        var queue = Queue()
        queue.post(notice("a", page: "plugins"), windowVisible: true, visiblePage: "plugins")
        #expect(queue.entries.isEmpty)
        #expect(queue.resolve("a") == false)
    }

    @Test
    func hiddenWindowDefersInOrderAndSkipsResolvedOnes() {
        var queue = Queue()
        queue.post(notice("a"), windowVisible: false, visiblePage: nil)
        queue.post(notice("b"), windowVisible: false, visiblePage: nil)
        queue.post(notice("c"), windowVisible: false, visiblePage: nil)
        queue.post(notice("ok", dropsWhenHidden: true), windowVisible: false, visiblePage: nil)
        #expect(queue.hasDeferred)
        #expect(queue.entries.isEmpty)

        #expect(queue.resolve("b") == false)
        queue.windowBecameVisible(visiblePage: "home")
        #expect(queue.hasDeferred == false)
        #expect(shownKeys(queue) == [["a"], ["c"]])
    }

    @Test
    func sameGroupMergesIntoOneCard() {
        var queue = Queue()
        queue.post(notice("lyrics", group: "launchFailed"), windowVisible: true, visiblePage: "home")
        queue.post(notice("weather", group: "launchFailed"), windowVisible: true, visiblePage: "home")
        queue.post(notice("import"), windowVisible: true, visiblePage: "home")
        #expect(shownKeys(queue) == [["lyrics", "weather"], ["import"]])

        queue.resolve("lyrics")
        #expect(shownKeys(queue) == [["weather"], ["import"]])
    }

    @Test
    func showsAtMostThreeAndCountsTheRest() {
        var queue = Queue()
        for key in ["a", "b", "c", "d", "e"] {
            queue.post(notice(key), windowVisible: true, visiblePage: "home")
        }
        #expect(shownKeys(queue) == [["a"], ["b"], ["c"]])
        #expect(queue.collapsedCount == 2)
    }
}
