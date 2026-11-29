import Foundation

/// Why the Codex trust step is incomplete (install succeeded; the UI shows an amber "Confirm trust" row).
public enum CodexTrustPendingReason: Sendable, Equatable {
    /// The codex executable was not found; the version gate cannot run.
    case codexBinaryMissing
    /// codex was found but the `--version` output cannot be parsed into a version (output form changed, raw snippet carried in the case).
    case codexVersionUnparsable(String)
    /// Version is outside the known trusted range; the hash algorithm is not guaranteed correct.
    case unsupportedCodexVersion(String)
    /// Trust entry write failed (read / write / parse problem).
    case trustWriteFailed

    /// Reason text written into the hook manifest (the cause can be identified by reading the on-disk file); its presence means trust is pending.
    public var diagnosticText: String {
        switch self {
        case .codexBinaryMissing: return "codexBinaryMissing"
        case .codexVersionUnparsable(let snippet): return "codexVersionUnparsable(\(snippet))"
        case .unsupportedCodexVersion(let version): return "unsupportedCodexVersion(\(version))"
        case .trustWriteFailed: return "trustWriteFailed"
        }
    }
}
