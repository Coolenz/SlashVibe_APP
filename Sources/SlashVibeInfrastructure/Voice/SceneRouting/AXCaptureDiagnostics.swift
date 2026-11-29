import ApplicationServices
import Foundation

/// Bounded metering of empty AX results: consumes only attributes already read, adds no IPC, and keeps no original text.
struct AXCaptureDiagnostics {
    private var roles: [String: Int] = [:]
    private var textRoles: [String: Int] = [:]
    private var valueChars = 0
    private var titleChars = 0
    private var descriptionChars = 0
    private var childStates: [String: Int] = [:]

    mutating func record(_ attributes: AXCandidateNodeAttributes) {
        // A fixed vocabulary both limits output size and keeps custom role content out of the logs.
        let role: String
        switch attributes.role {
        case "AXWindow", "AXGroup", "AXButton", "AXStaticText", "AXTextArea", "AXTextField",
             "AXScrollArea", "AXWebArea", "AXList", "AXRow", "AXTable", "AXImage", "AXLink":
            role = attributes.role!
        case nil: role = "missing"
        default: role = "other"
        }
        roles[role, default: 0] += 1
        let value = attributes.value?.count ?? 0
        let title = attributes.title?.count ?? 0
        let description = attributes.description?.count ?? 0
        valueChars += value
        titleChars += title
        descriptionChars += description
        if value + title + description > 0 { textRoles[role, default: 0] += 1 }
    }

    mutating func recordChildren(status: AXError, count: Int?) {
        let state: String
        switch status {
        case .attributeUnsupported: state = "unsupported"
        case .noValue: state = "no_value"
        case .success:
            state = count.map { $0 == 0 ? "empty" : "nonempty" } ?? "invalid_value"
        default: state = "error"
        }
        childStates[state, default: 0] += 1
    }

    var summary: String {
        "roles=\(histogram(roles)) textRoles=\(histogram(textRoles)) valueChars=\(valueChars) titleChars=\(titleChars) descriptionChars=\(descriptionChars) children=\(histogram(childStates))"
    }

    private func histogram(_ counts: [String: Int]) -> String {
        counts.isEmpty ? "none" : counts.keys.sorted().map { "\($0):\(counts[$0]!)" }.joined(separator: ",")
    }
}
