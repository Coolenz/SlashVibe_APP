import Foundation

/// Cloud ASR session events (server → client), mapped 1:1 to WS messages.
/// Relative to the server wire, fields the client does not need have been trimmed: opened.model / final.model (redundant echo),
/// polishDone.original (== final for a single utterance), token counts (diagnostic, go to logs),
/// final.secondPassTrace and polishDone.contextTrace (DEBUG trace
/// is not decoded — deep observation goes through the server sessionId log chain, and the client keeps only the `secondPass` draft-source conclusion).
/// opened.sessionId is kept: the client persists it into DictationRecord for cross-end correlation (grep server logs),
/// the server has its own OTel trace for distributed tracing, so sessionId is redundant to the server.
public enum SpeechEvent: Sendable, Equatable {
    case opened(sessionID: String?)                   // session established; sessionId comes from the server's opened, nil = not carried
    case speechStarted                                // first human voice detected
    /// Final ASR text of one utterance (the second-pass draft when the second pass delivered in time). secondPass (whole-session
    /// semantics): second-pass conclusion used/missed/engine_error (single source of the vocabulary is server
    /// internal/metrics); nil = second pass not triggered, entering dictation records for trigger frequency and conclusion distribution statistics.
    case final(text: String, secondPass: String?)
    case utteranceEnded                               // upstream stream ended, final delivered
    case polishDone(polished: String, changed: Bool, status: VoicePolishStatus, errorCode: String?)  // polish complete (changed=false still sends the original text; status explicitly marks success/failure fallback; errorCode is non-nil only when status=failed — timeout/upstream/no_choices/finalize_fallback (server vocabulary internal/metrics))
    case closed                                       // server wrap-up, client closes WS
    case error(code: String, message: String, fatal: Bool)
}

/// Polish execution status (a direct mapping of the server's polishDone.status).
public enum VoicePolishStatus: String, Sendable, Equatable {
    /// Polish succeeded (changed indicates whether there were changes).
    case ok
    /// Polish failed, and the result falls back to the original text (LLM error / empty response).
    case failed
}
