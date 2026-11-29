import Foundation

/// Frozen-window visual line capture (scene-routing.md "Window freezing and OCR").
///
/// The implementation belongs to Infrastructure: it freezes the target window at the same linearization point captured at the key-down anchor
/// (AX focused window → exact CGWindowID binding, no fallback), takes a single frame from the frozen window and runs OCR.
/// Domain sees only "the whole capture result of this session"; it is called at most once per session,
/// and the key-up deadline is expressed by the caller through task cancellation.
public protocol HostScreenLineSource: Sendable {
    /// The OCR language set is chosen by the implementation and decoupled from the dictation language: dictation language ≠ screen content language,
    /// and Vision's recognition language list decodes by priority, so putting the dictation language first would miss whole blocks when mismatched.
    func captureLines() async -> HostScreenLinesCaptureResult
}

/// Immutable result snapshot of one frozen-window capture.
public struct HostScreenLineSnapshot: Sendable, Equatable {
    /// OCR element: one element per visual block (multiple lines within a block joined by \n), vertical-first: blocks whose left edges are roughly aligned are read top to bottom, then it moves right.
    /// Icon misread residue, pure digits/symbols and timestamp-like content are filtered; case, symbols, internal whitespace and repeats are preserved.
    public let lines: [String]
    /// Line-level rectangles: the outer array aligns with `lines` by index (one array per block),
    /// and the inner aligns with the `\n` sub-lines within a block (sub-line rect = union of the fragment bboxes in the line).
    /// The coordinate system is the same domain as AX capture — global screen coordinates (top-left origin, points); Infrastructure
    /// does the screenshot pixel domain → global domain conversion at the adapter exit, and cross-source spatial dedup compares the two sources' rectangles directly on this basis.
    /// Serves only cross-source spatial dedup and DEBUG, and does not enter the wire; nil = no geometry (window frame / image degenerate).
    public let lineRects: [[HostScreenRect?]]?
    /// Freeze moment (the time captured at the key-down anchor).
    public let capturedAt: Date

    public init(lines: [String], lineRects: [[HostScreenRect?]]? = nil, capturedAt: Date) {
        self.lines = lines
        self.lineRects = lineRects
        self.capturedAt = capturedAt
    }

    /// Total character count of all lines (for log metering, consistent with the chars scope in capture logs).
    public var charCount: Int {
        lines.reduce(0) { $0 + $1.count }
    }
}

/// Failure is an explicit business result (this session has no visual context), not a thrown error:
/// the reason enum is this protocol's domain error (following "every Domain protocol is paired with an error enum"),
/// the implementation side logs a failure reason, and the session continues as usual (ordinary dictation).
public enum HostScreenLinesCaptureResult: Sendable, Equatable {
    case captured(HostScreenLineSnapshot)
    case unavailable(HostScreenLinesUnavailableReason)

    /// Stable token for DEBUG snapshots and logs.
    public var debugToken: String {
        switch self {
        case .captured: return "captured"
        case .unavailable(let reason): return reason.rawValue
        }
    }
}

/// Reasons visual capture is unavailable. `featureDisabled` / `deadlineExceeded` are synthesized by the caller (runner)
/// decisions; the adapter produces only permission and capture-failure reasons.
public enum HostScreenLinesUnavailableReason: String, Sendable, Equatable {
    /// `useScreenOCRContext` is off (privacy sub-switch, off by default).
    case featureDisabled
    /// Screen Recording is not authorized or the authorization was revoked (treated as the switch being off).
    case permissionDenied
    /// AX focused window → exact CGWindowID binding failed (the implementation already logged the failure reason).
    case windowBindingFailed
    /// The frozen window cannot be found in SCShareableContent / the first SCStream frame failed / protected or minimized window.
    case captureFailed
    /// Vision OCR error.
    case ocrFailed
    /// Finished only after key-up and discarded (decided by the caller).
    case deadlineExceeded
}
