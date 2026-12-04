import Foundation

/// Line increments: the newly appended complete lines of an append-only file (one of the four shared streams of the unified read layer).
///
/// - Contains only complete lines (without the trailing newline); an incomplete tail line stays in the buffer for the next batch.
/// - File truncation: the in-pool offset is reset to zero and re-read, and replayed lines are delivered as is (the consumer handles it idempotently).
/// - File disappearance (including compaction rename): that subscription's stream terminates; the manifest stream
///   (`SessionManifestSource`) delivers a new `recordPath`, and the consumer resubscribes on the new path.
public struct FileLineIncrement: Sendable, Equatable {
    /// The tracked file (the path is the subscription key; rename = new identity).
    public let fileURL: URL
    /// Newly added complete lines in this batch.
    public let lines: [String]

    public init(fileURL: URL, lines: [String]) {
        self.fileURL = fileURL
        self.lines = lines
    }
}

/// Line-increment stream: subscribe per file to new lines of an append-only file.
///
/// Producer (the tail pool, Infrastructure): stat-first gating (no read if the signature is unchanged),
/// handle reuse, and multiple subscribers of the same file share one read, all inside the pool; consumers see only lines.
/// Driving cadence is dispatched by the unified tick engine (the engine does not know file semantics and only wakes the read closure).
/// See `docs/modules/AgentMonitoring/design/read-layer.md` for details.
public protocol FileTailSource: Sendable {
    /// Subscribe to the subsequent new lines of a file starting from `offset`.
    /// `offset` is decided by the consumer: 0 = from the start, or a backward lookup of the start of the most recent turn
    /// (`RolloutFileLocator.lastMatchingLineStart`, avoiding a full replay of an overlong session);
    /// it must be a line-start byte offset, or the `FileTailStart.joinAtEnd` sentinel. Multiple subscribers of the same file
    /// each receive lines from the start they requested — those behind the pool cursor are caught up in one chunked read by the pool, and those ahead
    /// start delivery once the cursor passes them; physical reads are always shared. Cancelling the subscription (task cancellation) releases
    /// in-pool tracking.
    func increments(
        for fileURL: URL,
        startingAt offset: UInt64
    ) -> AsyncStream<FileLineIncrement>
}

/// The "from the current end" sentinel of `FileTailSource.increments`: replays no history,
/// and receives only lines added after the subscription. The consumer need not (and must not) stat the file length itself — locating
/// the end is the pool's physical access.
public enum FileTailStart {
    public static let joinAtEnd: UInt64 = .max
}

/// Boundary failure vocabulary (the Infra adapter maps at the boundary; the stream does not throw; failure = stream termination + diagnostics).
public enum FileTailError: Error, Sendable, Equatable {
    /// The file is persistently unreadable (permissions / corruption; occasional absence goes through subscription termination, not here).
    case unreadable(detail: String)
}
