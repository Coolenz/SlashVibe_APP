import Foundation

/// Queueing rules for floating notices:
/// - The same issue (`key`) from the same source pops up only once, and can pop up again only after `resolve`; if the cause changes the caller changes the key.
/// - When the source page is being displayed it does not pop up and is not kept for later.
/// - When the main window is not visible it is held, and `hasDeferred` feeds the menu bar red dot; once the window is visible they pop up in order of occurrence, and those already `resolve`d in the meantime do not pop up.
/// - Issues in the same group (`group`) are merged into one card while still displayed.
/// It handles only order and visibility; copy and timing belong to the UI.
public struct NoticeQueue<Content> {
    public struct Notice {
        public let key: String
        public let group: String?
        public let sourcePage: String
        /// When the window is not visible, discard directly without holding (notices such as "Recovered" that matter only in the moment).
        public let dropsWhenHidden: Bool
        public var content: Content

        public init(key: String, group: String? = nil, sourcePage: String,
                    dropsWhenHidden: Bool = false, content: Content) {
            self.key = key
            self.group = group
            self.sourcePage = sourcePage
            self.dropsWhenHidden = dropsWhenHidden
            self.content = content
        }
    }

    public struct Entry: Identifiable {
        public let id: UUID
        /// More than one is merged for display.
        public fileprivate(set) var notices: [Notice]
    }

    public static var maxVisible: Int { 3 }

    public private(set) var entries: [Entry] = []
    public private(set) var deferred: [Notice] = []
    /// Issues registered and not yet resolved: the basis for dedup, independent of whether they are still displayed.
    private var outstanding: Set<String> = []
    /// Issues that were actually popped up for the user to see: decides whether to show "Recovered" after resolve.
    private var announced: Set<String> = []

    public init() {}

    public var hasDeferred: Bool { !deferred.isEmpty }
    public var shownEntries: [Entry] { Array(entries.prefix(Self.maxVisible)) }
    public var collapsedCount: Int { max(0, entries.count - Self.maxVisible) }

    /// Register an issue; returns whether it is accepted (a duplicate key is not accepted).
    @discardableResult
    public mutating func post(_ notice: Notice, windowVisible: Bool, visiblePage: String?) -> Bool {
        guard !outstanding.contains(notice.key) else { return false }
        outstanding.insert(notice.key)
        guard windowVisible else {
            if !notice.dropsWhenHidden {
                deferred.append(notice)
            }
            return true
        }
        guard notice.sourcePage != visiblePage else { return true }
        present(notice)
        return true
    }

    /// The issue is resolved; returns whether it was ever popped up for the user.
    @discardableResult
    public mutating func resolve(_ key: String) -> Bool {
        outstanding.remove(key)
        deferred.removeAll { $0.key == key }
        removeFromEntries(key)
        return announced.remove(key) != nil
    }

    /// The user closes it or the timer expires: it is merely no longer displayed, and the issue still counts as registered.
    public mutating func dismiss(_ entryID: UUID) {
        entries.removeAll { $0.id == entryID }
    }

    public mutating func windowBecameVisible(visiblePage: String?) {
        let pending = deferred
        deferred = []
        for notice in pending where notice.sourcePage != visiblePage {
            present(notice)
        }
    }

    private mutating func present(_ notice: Notice) {
        announced.insert(notice.key)
        if let group = notice.group,
           let index = entries.firstIndex(where: { $0.notices.first?.group == group }) {
            entries[index].notices.append(notice)
            return
        }
        entries.append(Entry(id: UUID(), notices: [notice]))
    }

    private mutating func removeFromEntries(_ key: String) {
        for index in entries.indices {
            entries[index].notices.removeAll { $0.key == key }
        }
        entries.removeAll { $0.notices.isEmpty }
    }
}
