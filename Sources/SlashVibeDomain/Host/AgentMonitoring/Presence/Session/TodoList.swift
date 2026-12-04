import Foundation

/// The current status of a task-list item.
///
/// Semantics aligned with the provider's native enum: Claude TodoWrite and Codex `update_plan`
/// both use the three states pending / in_progress / completed.
public enum TodoItemStatus: String, Sendable, Equatable, Codable {
    case pending
    case inProgress
    case completed
}

/// One item in the current turn's task list.
///
/// The list is a full snapshot each time the provider calls the list tool; `TodoList` is replaced as a whole,
/// with no per-item merge. Items of Codex `update_plan` have no native ID; cross-snapshot identity is reflected jointly by
/// position + text, and Domain does not invent a synthetic ID.
public struct TodoItem: Sendable, Equatable, Codable {
    public let content: String
    public let status: TodoItemStatus

    public init(content: String, status: TodoItemStatus) {
        precondition(
            !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "todo item content must contain visible text"
        )
        self.content = content
        self.status = status
    }
}

/// The current turn's task list (snapshot).
///
/// Turn-level: attached to `Turn`, cleared when a new Turn is created; kept at Turn terminal so
/// the completion card can show the last snapshot. nil = no list.
public struct TodoList: Sendable, Equatable, Codable {
    public let summary: String?
    public let items: [TodoItem]
    public let occurredAt: Date

    public init(summary: String?, items: [TodoItem], occurredAt: Date) {
        precondition(
            summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "todo list summary must be nil or contain visible text"
        )
        self.summary = summary
        self.items = items
        self.occurredAt = occurredAt
    }
}
