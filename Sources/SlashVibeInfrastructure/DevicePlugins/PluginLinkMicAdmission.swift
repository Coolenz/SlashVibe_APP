import Foundation

/// Downlink admission of host → plugin microphone audio (the "stale means dropped" of plugin-link-v1 "Audio channel · Delivery principles"):
/// each connection has at most 1 frame in flight + 1 latest candidate. In flight ends on the connection finishing its write
/// as the signal -- when the peer reads slowly the socket buffer fills and the write never comes back, so a new frame only replaces the candidate and does not pile up in
/// the connection; a slow connection only drops its own stale frames, and other connections are unaffected.
struct PluginLinkMicAdmission {
    private var inFlight = false
    private var candidate: Data?
    /// Cumulative count of replaced candidate frames (goes into the host diagnostic log).
    private(set) var replacedCount = 0

    /// A new frame enters admission: with nothing in flight it is returned and written out on the spot; with something in flight it is recorded as the candidate (replacing the previous candidate)
    /// and nil is returned.
    mutating func offer(_ frame: Data) -> Data? {
        guard inFlight else {
            inFlight = true
            return frame
        }
        if candidate != nil {
            replacedCount += 1
        }
        candidate = frame
        return nil
    }

    /// The in-flight frame finished writing: if there is a candidate it becomes in-flight and is returned; with no candidate, in-flight returns to zero.
    mutating func writeFinished() -> Data? {
        guard let next = candidate else {
            inFlight = false
            return nil
        }
        candidate = nil
        return next
    }
}
