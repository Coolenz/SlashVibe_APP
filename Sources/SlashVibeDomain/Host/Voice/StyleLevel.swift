import Foundation

/// Polish style levels (formal/casual/excited/verycasual tone levels + the in-house structured level, corresponding one to one with
/// the on-the-wire values of `polish.styleLevel` in `session.start`, at the polish layer). Style levels change only punctuation,
/// case, blank lines and layout (structured additionally does enumeration → list, key-value → separate lines, number normalization, paragraphing),
/// with zero content words added or removed; a server-unknown/empty value falls to formal, and a scene without this level (e.g. private chat has no excited,
/// ai has only formal/structured) returns formal — the available-level matrix is broadcast via caps
/// `polishStyleLevels`, and the client decides which options to show accordingly.
public enum StyleLevel: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case formal
    case casual
    case excited
    case verycasual
    /// Structured level (in-house; changes layout, not tone): enumeration → list, key-value → separate lines, number normalization, paragraphing;
    /// zero content words added or removed, on in all five scenes (including ai; the template source of truth is the server's deploy/prompts/structured/).
    case structured
}
