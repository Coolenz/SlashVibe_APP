import Foundation

/// Target scenes of scene dictation (AI / email / work IM / private chat / fallback).
/// rawValue corresponds one to one with the on-the-wire value of `session.start`'s `sceneContext.scene`; unknown server values are normalized to other.
/// Codable is for persisting DEBUG debug snapshots as JSON (synthesized implementation, no separate on-the-wire form).
public enum Scene: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case ai
    case email
    case workIm = "work-im"
    case personalChat = "personal-chat"
    case other
}
