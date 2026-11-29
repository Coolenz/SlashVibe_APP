import Foundation

/// Session descriptor fields provided by a source in a given observation.
///
/// nil means the field was not observed this time; it does not mean clearing an existing value in SessionDescriptor.
/// Application reconciliation decides how non-empty candidate values from different sources are merged.
public struct SessionDescriptorObservation: Sendable, Equatable, Codable {
    public let title: String?
    public let workingDirectory: String?

    public init(
        title: String? = nil,
        workingDirectory: String? = nil
    ) {
        precondition(
            title != nil || workingDirectory != nil,
            "descriptor observation must contain at least one field"
        )
        precondition(
            title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "title must be nil or contain visible text"
        )
        precondition(
            workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "workingDirectory must be nil or non-empty"
        )

        self.title = title
        self.workingDirectory = workingDirectory
    }
}
