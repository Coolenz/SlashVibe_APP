import SlashVibeDomain

/// Hook lane assembly for a single provider: adapter, yield policy and cross-frame pairing mechanism.
/// Composition declares one per provider and bridge ingress consumes it generically — provider differences
/// stop here, and ingress does not know any specific provider.
public struct HookLaneConfiguration: Sendable {
    public let adapter: any HookObservationAdapter.Type
    public let policy: HookLanePolicy
    public let pairingMechanisms: Set<HookPairingMechanism>

    public init(
        adapter: any HookObservationAdapter.Type,
        policy: HookLanePolicy = HookLanePolicy(),
        pairingMechanisms: Set<HookPairingMechanism>
    ) {
        self.adapter = adapter
        self.policy = policy
        self.pairingMechanisms = pairingMechanisms
    }
}
