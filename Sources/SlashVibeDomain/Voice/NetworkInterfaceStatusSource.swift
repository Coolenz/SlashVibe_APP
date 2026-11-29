import Foundation

/// Network interface status (class A preflight scope): answers only "does this machine have a usable network interface",
/// and does no reachability probing — whether it can connect is a matter of the class B connection timeout (capture-settlement.md "failure classification").
public enum NetworkInterfaceStatus: Sendable, Equatable {
    case satisfied      // a usable interface exists (any of Wi-Fi / wired / hotspot / VPN)
    case unsatisfied    // no usable interface at all → class A failure on keyDown, microphone not started
}

public enum NetworkInterfaceStatusError: Error, Sendable, Equatable {
    /// The resident monitor has not yet produced its first path verdict (the millisecond-scale window after App launch).
    /// The preflight should let it through: a false kill (judging online as offline so the user cannot start recording) costs more than a miss (when truly offline it goes to class B and
    /// fails at settlement after stopping).
    case notReady
}

/// Network interface status source. Infrastructure implements it with a resident NWPathMonitor: started at launch,
/// caching the latest path; this query reads the cache and does not build a monitor on the spot.
public protocol NetworkInterfaceStatusSource: Sendable {
    func currentStatus() async throws -> NetworkInterfaceStatus
}
