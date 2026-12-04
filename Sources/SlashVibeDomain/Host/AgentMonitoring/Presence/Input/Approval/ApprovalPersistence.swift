/// Approval validity tiers: the subset the agent declares and SlashVibe allows to be submitted.
///
/// Models only `session` (do not ask again within this session). `always` (cross-session persistent
/// authorization written to config) is not offered on the island and does not enter Domain — the adapter filters it out of
/// the `_meta.persist` declaration; if it is opened up in the future, the adapter opens it up, and Domain does not change shape.
public enum ApprovalPersistence: String, Sendable, Equatable, Hashable, Codable {
    /// Do not ask again for the same approval key within this session.
    case session
}
