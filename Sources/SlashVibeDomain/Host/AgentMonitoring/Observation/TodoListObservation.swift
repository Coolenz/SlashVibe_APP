import Foundation

/// Snapshot content of a task-list item provided by a source.
///
/// Infrastructure handles parsing, redaction and length limits; the status semantics match the presence-side
/// `TodoItemStatus`. Items have no native ID (Codex `update_plan`); identity is reflected jointly by
/// position + text.
public struct TodoItemObservation: Sendable, Equatable, Codable {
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

/// A full snapshot of the current turn's task list provided by the source.
///
/// Each task-list tool call replaces the whole list; `summary` is the Codex `update_plan`
/// `explanation` (optional, used by the UI as a card summary).
public struct TodoListObservation: Sendable, Equatable, Codable {
    public let summary: String?
    public let items: [TodoItemObservation]

    public init(summary: String?, items: [TodoItemObservation]) {
        precondition(
            summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "todo list summary must be nil or contain visible text"
        )
        self.summary = summary
        self.items = items
    }
}
