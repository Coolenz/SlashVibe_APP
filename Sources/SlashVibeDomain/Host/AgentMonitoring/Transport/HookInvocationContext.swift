import Foundation

/// Allowlisted environment fields at hook invocation time, collected by the relay together when capturing the hook stdin.
///
/// This type carries only the minimal environment information needed across layers; the concrete terminal identification, process identity and jump target
/// derivation is the responsibility of each provider adapter. `capturedAt` is the best known time the external fact occurred.
public struct HookInvocationContext: Sendable, Equatable, Codable {
    public let bundleIdentifier: String?
    public let capturedAt: Date
    public let cwd: String?
    public let parentPid: Int32?
    public let termProgram: String?
    public let termSessionId: String?
    public let tmuxPane: String?
    public let tty: String?

    public init(
        bundleIdentifier: String?,
        capturedAt: Date,
        cwd: String?,
        parentPid: Int32?,
        termProgram: String?,
        termSessionId: String?,
        tmuxPane: String?,
        tty: String?
    ) {
        self.bundleIdentifier = bundleIdentifier?.nilIfEmpty
        self.capturedAt = capturedAt
        self.cwd = cwd?.nilIfEmpty
        self.parentPid = parentPid
        self.termProgram = termProgram?.nilIfEmpty
        self.termSessionId = termSessionId?.nilIfEmpty
        self.tmuxPane = tmuxPane?.nilIfEmpty
        self.tty = tty?.nilIfEmpty
    }

    enum CodingKeys: String, CodingKey {
        case bundleIdentifier = "bundle_identifier"
        case capturedAt = "captured_at"
        case cwd
        case parentPid = "parent_pid"
        case termProgram = "term_program"
        case termSessionId = "term_session_id"
        case tmuxPane = "tmux_pane"
        case tty
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawCapturedAt = try container.decode(String.self, forKey: .capturedAt)
        let capturedAt: Date
        if let parsed = try? Date(rawCapturedAt, strategy: Date.ISO8601FormatStyle()) {
            capturedAt = parsed
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .capturedAt,
                in: container,
                debugDescription: "captured_at is not ISO 8601: \(rawCapturedAt)"
            )
        }
        self.bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)?.nilIfEmpty
        self.capturedAt = capturedAt
        self.cwd = try container.decodeIfPresent(String.self, forKey: .cwd)?.nilIfEmpty
        self.parentPid = try container.decodeIfPresent(Int32.self, forKey: .parentPid)
        self.termProgram = try container.decodeIfPresent(String.self, forKey: .termProgram)?.nilIfEmpty
        self.termSessionId = try container.decodeIfPresent(String.self, forKey: .termSessionId)?.nilIfEmpty
        self.tmuxPane = try container.decodeIfPresent(String.self, forKey: .tmuxPane)?.nilIfEmpty
        self.tty = try container.decodeIfPresent(String.self, forKey: .tty)?.nilIfEmpty
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encode(
            capturedAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
            forKey: .capturedAt
        )
        try container.encodeIfPresent(cwd, forKey: .cwd)
        try container.encodeIfPresent(parentPid, forKey: .parentPid)
        try container.encodeIfPresent(termProgram, forKey: .termProgram)
        try container.encodeIfPresent(termSessionId, forKey: .termSessionId)
        try container.encodeIfPresent(tmuxPane, forKey: .tmuxPane)
        try container.encodeIfPresent(tty, forKey: .tty)
    }
}

extension String {
    /// Treat an empty string as nil, to avoid carrying a missing field into Domain as a valid value.
    fileprivate var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
