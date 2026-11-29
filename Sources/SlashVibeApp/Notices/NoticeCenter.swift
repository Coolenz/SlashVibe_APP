import Foundation
import SlashVibeApplication
import SlashVibeDomain

/// The single entry point of the global error floating window.
/// Queueing rules live in `NoticeQueue`; this adds main-window visibility, the current page and a one-time published snapshot.
/// The recording capsule does not go through here.
@MainActor
final class NoticeCenter: ObservableObject {
    enum Level: Equatable {
        case error, warning, recovered, info

        /// Display duration; pauses and resets on hover.
        func duration(developer: Bool) -> TimeInterval {
            if developer { return 8 }
            switch self {
            case .error, .warning: return 10
            case .recovered, .info: return 4
            }
        }
    }

    enum Icon {
        case plugin(DevicePluginStatus)
        case asset(String)
    }

    struct Action: Identifiable {
        let id = UUID()
        let title: String
        var isPrimary = false
        /// Action that copies to the clipboard: after the click the button briefly shows "Copied"; otherwise the user cannot tell whether the copy succeeded.
        var isCopy = false
        let perform: @MainActor () -> Void
    }

    /// Title and action of this group when merged within a group; used only on merged cards.
    struct GroupSummary {
        let title: (Int) -> String
        var actions: [Action] = []
    }

    struct Content {
        var level: Level
        var icon: Icon
        var sourceName: String
        var sourceKind: String
        var title: String
        var body: String?
        var technicalDetail: String?
        var actions: [Action] = []
        /// Protocol and rendering errors shown only in developer mode: shorter duration, technical details expanded by default.
        var isDeveloperDetail = false
        var groupSummary: GroupSummary?
        var postedAt = Date()
    }

    struct Snapshot {
        var entries: [NoticeQueue<Content>.Entry] = []
        var collapsedCount = 0
        var hasDeferred = false
    }

    @Published private(set) var snapshot = Snapshot()
    private var queue = NoticeQueue<Content>()
    private var windowVisible = false
    private var visiblePage: String?

    /// Registers a problem. `key` identifies the source and the problem; when the cause changes use a new key and `resolve` the old one first.
    func post(key: String, group: String? = nil, page: String, dropsWhenHidden: Bool = false, _ content: Content) {
        let notice = NoticeQueue<Content>.Notice(
            key: key, group: group, sourcePage: page, dropsWhenHidden: dropsWhenHidden, content: content)
        guard queue.post(notice, windowVisible: windowVisible, visiblePage: visiblePage) else { return }
        commit()
    }

    /// A one-off operation failure: not tied to a source page (it happened on this very page), always shown.
    func postOperationFailure(icon: Icon, source: String, title: String, body: String? = nil,
                              level: Level = .error, detail: String? = nil, actions: [Action] = []) {
        post(key: "operation.\(UUID().uuidString)", page: "",
             Content(level: level, icon: icon, sourceName: source, sourceKind: source,
                     title: title, body: body, technicalDetail: detail, actions: actions))
    }

    /// The problem is resolved; returns whether it was shown to the user (decides whether to show "Recovered").
    @discardableResult
    func resolve(_ key: String) -> Bool {
        let announced = queue.resolve(key)
        commit()
        return announced
    }

    func dismiss(_ entryID: UUID) {
        queue.dismiss(entryID)
        commit()
    }

    func setWindowVisible(_ visible: Bool) {
        guard visible != windowVisible else { return }
        windowVisible = visible
        if visible {
            queue.windowBecameVisible(visiblePage: visiblePage)
        }
        commit()
    }

    /// The page currently shown in the main window; uses the same identifiers as `post(page:)` (`NoticePage`).
    func setVisiblePage(_ page: String?) {
        visiblePage = page
    }

    private func commit() {
        snapshot = Snapshot(entries: queue.entries, collapsedCount: queue.collapsedCount,
                            hasDeferred: queue.hasDeferred)
    }
}

/// Source page identifier of a floating notice: maps one-to-one to main window navigation.
enum NoticePage {
    static let home = "home"
    static let records = "records"
    static let dictionary = "dictionary"
    static let plugins = "plugins"
    static let settings = "settings"
    static func plugin(_ id: String) -> String { "plugin:\(id)" }
}
