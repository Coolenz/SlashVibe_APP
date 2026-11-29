import Foundation

/// Manifest entry: a session's public metadata at the discovery layer (the shallowest shared layer).
///
/// Describes only "this session exists in the provider's records, what it is called, when it was last active, where its file is,
/// and whether it is archived". Business parse results (turn / approval / observation) are derived by consumers from the line-increment stream
/// (`FileTailSource`) or the connection stream, and do not enter this entry. See
/// `docs/modules/AgentMonitoring/design/read-layer.md`.
///
/// Semantic conventions:
/// - `title` = the current session name (the provider's native name first, falling back to title when missing). A live value:
///   a value after the user manually renames must arrive with the entry's re-delivery; nil = this source cannot supply it right now, not a terminal state,
///   and later re-delivery can fill it in.
/// - Entries are idempotent: delivering the same content repeatedly has no side effects.
/// - Multiple entries for the same `sessionID` are merged last-writer-wins in arrival order (the consumer builds the table);
///   a `title` change of an already-built session must land as a descriptor observation handed to the reducer, and taking only
///   the first value at card-build time is a violation (for the consumer's duty see the `PersistedSessionOwner` contract).
/// - Archiving is the only removal signal; a provider-side hard delete produces no tombstone.
public struct SessionManifestEntry: Sendable, Equatable {
    public let sessionID: SessionID
    /// The current session name (a live value, following user renames with re-delivery); nil = this source cannot supply it right now, not a terminal state.
    public var title: String?
    /// Latest activity time, semantics = **real turn activity** (user input or the model work it triggers).
    /// Touch-type writes — loading, process launch, state writeback, file mtime — must not pass as an activity value:
    /// Codex `threads.updated_at` and Claude registry `updatedAt` are both written by "first
    /// load / GUI opening an old session spawning the host process", and measurements show they would re-enter the 24h discovery window out of nowhere.
    /// When the source cannot supply a true value it hands over nil; when the source can only deliver a touch value, the consumer ingress must verify
    /// against a true value before admission (the Claude registry branch takes the timestamp of the transcript's last turn row as authoritative).
    public var lastActivityAt: Date?
    /// The current persistent file path (rollout / transcript). Index-type sources may temporarily be unable to supply it (nil);
    /// after a compaction rename the persistent index source delivers the new value.
    public var recordPath: URL?
    /// Archived on the provider side (threads.archived / GUI repo archive flag).
    public var isArchived: Bool

    public init(
        sessionID: SessionID,
        title: String? = nil,
        lastActivityAt: Date? = nil,
        recordPath: URL? = nil,
        isArchived: Bool = false
    ) {
        self.sessionID = sessionID
        self.title = title
        self.lastActivityAt = lastActivityAt
        self.recordPath = recordPath
        self.isArchived = isArchived
    }
}

/// Manifest snapshot stream: arrival and updates of session entries (one of the four shared streams of the unified read layer).
///
/// Producers (Infrastructure owners, one physical read, multiple derivations): the Codex threads
/// index source / Claude registry source / Claude GUI repo source; on FSEvents triggers they deliver changed entries,
/// and a TTL reconciliation re-delivers everything (the carrier for gate re-evaluation and live-value refresh of tracked sessions). Cold-start batches
/// and wrap-up of entries for exited processes are all digested by the owner, and polling sources and event sources are isomorphic to consumers.
///
/// Subscribe-method semantics: each call returns an independent new stream (an AsyncStream is a single-consumer sequence —
/// two concurrent `for await` iterations over the same stream would compete for elements, and cancelling the consuming task terminates the stream
/// instance). The owner fans out internally to all subscribers, and replays the current full set from an in-memory snapshot at subscription; consumers
/// (ingress, derived trackers) resubscribe on every activation, and deactivation only cancels their own subscription.
/// The model for fan-out mechanics: the actor owner (`CodexThreadsIndexOwner`); the shared sync-family piece
/// (`StreamFanout`) is used only for components whose entry point sits inside a sync callback / someone else's critical section.
public protocol SessionManifestSource: Sendable {
    func makeEntriesStream() async -> AsyncStream<SessionManifestEntry>
}

/// Boundary failure vocabulary (the Infra adapter maps at the boundary; the stream does not throw; failure = stream termination + diagnostics).
/// Schema drift is validated and explicitly thrown when the owner opens (visible on the startup path), and encountering drift again at runtime
/// terminates the stream — neither path silently degrades.
public enum SessionManifestError: Error, Sendable, Equatable {
    /// Persistent index schema drift (threads table column missing / meaning changed).
    case schemaDrift(detail: String)
    /// The index file is unreadable / corrupt (session_index.jsonl, registry, GUI repo).
    case indexUnavailable(detail: String)
}

/// Discovery owner: 1..N per provider, the only place entitled to directly read that provider's on-disk format.
/// **Bounded clause**: the manifest must be bounded, and chosen in descending order of the same activity key as the admission window
/// (monotonicity invariant: qualifying entries inside the window ⊆ manifest, so a session cannot be missed from discovery due to truncation); the boundary
/// mechanism is free per provider (SQL top-N / live-process filter / time-window filter), but must
/// exist and be statable. When the delivered count hits the cap a truncation log is written — a scale assumption hitting the limit is visible.
public protocol SessionManifestSourceOwner: MonitoringLifecycle, ManifestReconciliation, SessionManifestSource {}
