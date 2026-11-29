import Foundation

/// Hook payload text redaction and truncation, provider-agnostic.
///
/// Trim then treat empty as nil; non-empty is truncated to a safe length to keep long text out of the Domain.
public enum HookText {
    public static func sanitized(_ value: String?, max: Int = 1_200) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        guard text.count <= max else {
            return String(text.prefix(max))
        }
        return text
    }
}
