import Foundation
import SlashVibeDomain

/// Common judgment from registry entry → holding process (shared by the liveness probe and the jump derivation resolver,
/// preventing drift between the two places — "who is the holding process" must have exactly one answer).
enum ClaudeSessionHolding {

    /// Tolerance for the PID reuse consistency check: registry entries are written within seconds of process start, and a whole-minute
    /// margin only blocks reused entries whose "kernel start time is clearly later than the self-reported session start".
    static let pidReuseSlack: TimeInterval = 60

    /// SDK direct-connection entry family (headless `claude -p` / TS / Python SDK one-shot
    /// sessions in a clean environment); the holding judgment excludes the whole family. For value-domain calibration see design/claude.md "Claude → headless entry
    /// filtering".
    static let sdkEntrypoints: Set<String> = ["sdk-cli", "sdk-ts", "sdk-py"]

    /// Non-interactive session kinds self-declared by the upstream registry (background task / daemon / daemon worker),
    /// excluded by the holding judgment. `-p` one-shot sessions do not carry this marker (the writer defaults to "interactive"),
    /// so headless cannot be blocked by kind — see the calibration record in the same section.
    static let nonInteractiveKinds: Set<String> = ["bg", "daemon", "daemon-worker"]

    /// Interactive entry: SDK direct-connection families and bg / daemon entries take no part in ownership. Unknown values of entrypoint /
    /// kind are let through (blacklist policy, to avoid wrongly killing future legitimate entries); drift observation lives in the
    /// registry source reconciliation (`ClaudeSessionRegistryOwner`).
    static func isInteractive(_ entry: ClaudeSessionRegistryEntry) -> Bool {
        if let kind = entry.kind {
            guard !nonInteractiveKinds.contains(kind) else { return false }
        }
        if let entrypoint = entry.entrypoint {
            guard !sdkEntrypoints.contains(entrypoint) else { return false }
        }
        return true
    }

    /// PID reuse defense: the entry's self-declared session start time must not be too much earlier than the process start time recorded by the kernel
    /// — otherwise the PID has been reused by a younger process and the entry is an orphan. If either piece of evidence is missing →
    /// rely only on the live process set for the judgment.
    static func isSameProcessGeneration(
        _ entry: ClaudeSessionRegistryEntry,
        processStartTime: (pid_t) -> Date?
    ) -> Bool {
        guard let claimedStart = entry.startedAt,
              let kernelStart = processStartTime(entry.pid) else {
            return true
        }
        return kernelStart.timeIntervalSince(claimedStart) <= pidReuseSlack
    }

    /// Holding PID of a session: interactive entry ∧ live process ∧ same process instance (pid + start time consistent, against reuse). With multiple hits take the smallest PID,
    /// to keep the judgment deterministic.
    static func holdingPID(
        for productSessionID: String,
        entries: [ClaudeSessionRegistryEntry],
        livePIDs: Set<Int32>,
        processStartTime: (pid_t) -> Date?
    ) -> pid_t? {
        entries
            .filter {
                $0.productSessionID == productSessionID
                    && isInteractive($0)
                    && livePIDs.contains($0.pid)
                    && isSameProcessGeneration($0, processStartTime: processStartTime)
            }
            .map(\.pid)
            .min()
    }
}
