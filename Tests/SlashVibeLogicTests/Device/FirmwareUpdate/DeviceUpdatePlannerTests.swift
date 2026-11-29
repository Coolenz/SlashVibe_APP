import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct DeviceUpdatePlannerTests {
    private func p4Target(_ version: String, requiresTx: String? = nil) -> P4FirmwareReleaseTarget {
        P4FirmwareReleaseTarget(version: P4FirmwareVersion(string: version)!,
                                url: URL(string: "https://download.slashvibe.ai/p4.bin")!,
                                sha256: String(repeating: "a", count: 64), sizeBytes: 1,
                                assets: nil,
                                requiresTxVersion: requiresTx.flatMap { TXFirmwareVersion(string: $0) })
    }

    private func txTarget(_ version: String) -> TXFirmwareReleaseTarget {
        TXFirmwareReleaseTarget(version: TXFirmwareVersion(string: version)!,
                                url: URL(string: "https://download.slashvibe.ai/tx.bin")!,
                                sha256: String(repeating: "a", count: 64), sizeBytes: 1)
    }

    private func rxTarget(_ version: String, requiresTx: String? = nil) -> RXFirmwareReleaseTarget {
        RXFirmwareReleaseTarget(version: RXFirmwareVersion(string: version)!,
                                url: URL(string: "https://download.slashvibe.ai/rx.bin")!,
                                sha256: String(repeating: "a", count: 64), sizeBytes: 1,
                                requiresTxVersion: requiresTx.flatMap { TXFirmwareVersion(string: $0) })
    }

    private func releaseSet(id: String, minApp: String? = nil,
                            p4: P4FirmwareReleaseTarget? = nil,
                            tx: TXFirmwareReleaseTarget? = nil,
                            rx: RXFirmwareReleaseTarget? = nil) -> DeviceFirmwareReleaseSet {
        DeviceFirmwareReleaseSet(id: id, minAppVersion: minApp, notesZh: "n", notesEn: "n",
                                 p4: p4, tx: tx, rx: rx)
    }

    private func manifest(_ sets: [DeviceFirmwareReleaseSet]) -> UpdateManifest {
        UpdateManifest(app: nil, deviceSets: sets)
    }

    private func versions(p4: String? = "0.3.55", tx: UInt32? = 16842860, rx: UInt32? = 16777253) -> DeviceFirmwareReportedVersions {
        DeviceFirmwareReportedVersions(p4: p4.flatMap { P4FirmwareVersion(string: $0) },
                                       tx: tx.flatMap { TXFirmwareVersion(packed: $0) },
                                       rx: rx.flatMap { RXFirmwareVersion(packed: $0) })
    }

    private func plan(_ sets: [DeviceFirmwareReleaseSet], appVersion: String = "0.3.6",
                      reported: DeviceFirmwareReportedVersions, recorded: DeviceFirmwareReportedVersions = .none) -> DeviceUpdatePlan {
        DeviceUpdatePlanner.plan(manifest: manifest(sets), appVersion: appVersion, reported: reported, recorded: recorded)
    }

    // MARK: Reported and known

    /// Plan only the strictly older end per endpoint: P4 / RX single end, both ends, TX entries are all decided by the same rule.
    @Test
    func plansOnlyStrictlyOlderTargetsPerTarget() {
        let set = releaseSet(id: "s1", p4: p4Target("0.3.60"), rx: rxTarget("1.0.0.37"))
        let firstPlan = plan([set], reported: versions())
        guard case let .update(setID, targets) = firstPlan else {
            Issue.record("expected update, got \(firstPlan)")
            return
        }
        #expect(setID == "s1")
        #expect(targets.p4 != nil)
        #expect(targets.rx == nil)
        #expect(targets.tx == nil)

        let rxOnly = plan([releaseSet(id: "s1", rx: rxTarget("1.0.0.38"))], reported: versions())
        guard case let .update(_, rxTargets) = rxOnly else {
            Issue.record("expected update, got \(rxOnly)")
            return
        }
        #expect(rxTargets.rx != nil && rxTargets.p4 == nil)

        let both = plan([releaseSet(id: "s1", p4: p4Target("0.3.60"), rx: rxTarget("1.0.0.38"))], reported: versions())
        guard case let .update(_, bothTargets) = both else {
            Issue.record("expected update, got \(both)")
            return
        }
        #expect(bothTargets.p4 != nil && bothTargets.rx != nil)

        // Engineering environment path: if the manifest has a TX entry it is planned as usual (the Pro edition manifest has no TX entry, an operations discipline)
        let txSet = releaseSet(id: "s1", tx: txTarget("1.1.0.110"), rx: rxTarget("1.0.0.37"))
        let txPlan = plan([txSet], reported: versions())
        guard case let .update(_, txTargets) = txPlan else {
            Issue.record("expected update, got \(txPlan)")
            return
        }
        #expect(txTargets.tx != nil)
        #expect(txTargets.rx == nil)
    }

    @Test
    func currentOrNewerDeviceIsUpToDateWithoutDowngrade() {
        let current = releaseSet(id: "s1", p4: p4Target("0.3.55"), rx: rxTarget("1.0.0.37"))
        #expect(plan([current], reported: versions()) == .upToDate)
        let older = releaseSet(id: "s2", p4: p4Target("0.3.54"))
        #expect(plan([older], reported: versions()) == .upToDate)
        #expect(plan([], reported: versions()) == .upToDate)
    }

    /// Take only the first combination, no stitching across combinations: to ship firmware to an endpoint, write it into the same combination.
    @Test
    func onlyFirstSetIsEvaluated() {
        let current = releaseSet(id: "s1", rx: rxTarget("1.0.0.37"))
        let newerInSecond = releaseSet(id: "s2", rx: rxTarget("1.0.0.38"))
        #expect(plan([current, newerInSecond], reported: versions()) == .upToDate)
    }

    // MARK: Reported missing → local record → owed

    /// The device reports no version and this machine has no record: debt, remind and allow install (server authoritative);
    /// when one end cannot be read and the other end really reports an older version, the unknown end likewise enters the plan.
    @Test
    func unknownVersionWithoutRecordOwesUpdate() {
        let set = releaseSet(id: "s1", p4: p4Target("0.3.60"), tx: txTarget("1.1.0.110"))
        let firstPlan = plan([set], reported: .none)
        guard case let .update(_, targets) = firstPlan else {
            Issue.record("expected update, got \(firstPlan)")
            return
        }
        #expect(targets.p4 != nil)
        #expect(targets.tx != nil)

        let mixedSet = releaseSet(id: "s1", p4: p4Target("0.3.60"), rx: rxTarget("1.0.0.38"))
        let mixed = plan([mixedSet], reported: versions(p4: nil))
        guard case let .update(_, mixedTargets) = mixed else {
            Issue.record("expected update, got \(mixed)")
            return
        }
        #expect(mixedTargets.rx != nil)
        #expect(mixedTargets.p4 != nil)
    }

    /// Local records replace unreadable reported values; when all declared ends are up to date there is no debt.
    @Test
    func recordedVersionSubstitutesForUnreadableReport() {
        let set = releaseSet(id: "s1", p4: p4Target("0.3.60"), tx: txTarget("1.1.0.110"))
        // The last thing this machine installed on P4 is 0.3.60 → not owed; the TX record is an old version → owed.
        let recorded = versions(p4: "0.3.60", tx: 16842860, rx: nil)
        let recordedPlan = plan([set], reported: .none, recorded: recorded)
        guard case let .update(_, targets) = recordedPlan else {
            Issue.record("expected update, got \(recordedPlan)")
            return
        }
        #expect(targets.p4 == nil)
        #expect(targets.tx != nil)

        let currentSet = releaseSet(id: "s1", p4: p4Target("0.3.60"), rx: rxTarget("1.0.0.38"))
        let allRecorded = versions(p4: "0.3.60", tx: nil, rx: 16777254)
        #expect(plan([currentSet], reported: .none, recorded: allRecorded) == .upToDate)
    }

    /// A reported version takes precedence over the record: if the device was flashed back to an old version elsewhere, it is owed even if the record says it is current; if the device reports current, it is not owed even if the record is stale.
    @Test
    func reportedVersionTakesPrecedenceOverRecord() {
        let set = releaseSet(id: "s1", p4: p4Target("0.3.60"))
        let staleRecord = versions(p4: "0.3.60", tx: nil, rx: nil)
        let owes = plan([set], reported: versions(p4: "0.3.55", tx: nil, rx: nil), recorded: staleRecord)
        guard case let .update(_, targets) = owes else {
            Issue.record("expected update, got \(owes)")
            return
        }
        #expect(targets.p4 != nil)

        let oldRecord = versions(p4: "0.3.50", tx: nil, rx: nil)
        #expect(plan([set], reported: versions(p4: "0.3.60", tx: nil, rx: nil), recorded: oldRecord) == .upToDate)
    }

    // MARK: Threshold

    @Test
    func minAppVersionGateRequiresAppUpdateFirst() {
        let set = releaseSet(id: "s1", minApp: "0.4.0", p4: p4Target("0.3.60"))
        #expect(plan([set], appVersion: "0.3.6", reported: versions()) == .requiresAppUpdate(minAppVersion: "0.4.0"))

        let allowed = plan([set], appVersion: "0.4.0", reported: versions())
        guard case .update = allowed else {
            Issue.record("expected update when app meets floor, got \(allowed)")
            return
        }
    }

    /// The threshold applies only when something is owed: a device that is already current should not be asked to upgrade the App.
    @Test
    func minAppVersionGateOnlyAppliesWhenSomethingIsOwed() {
        let set = releaseSet(id: "s1", minApp: "0.4.0", p4: p4Target("0.3.55"))
        #expect(plan([set], appVersion: "0.3.6", reported: versions()) == .upToDate)
    }

    /// When the threshold blocks, directly give "upgrade the App first" and do not silently fall back to an older combination behind it (falling back would pin the device at an intermediate version).
    @Test
    func minAppVersionGateDoesNotFallBackToOlderSet() {
        let gated = releaseSet(id: "s1", minApp: "0.4.0", rx: rxTarget("1.0.0.38"))
        let applicable = releaseSet(id: "s2", rx: rxTarget("1.0.0.38"))
        #expect(plan([gated, applicable], appVersion: "0.3.6", reported: versions()) == .requiresAppUpdate(minAppVersion: "0.4.0"))
    }

    /// requiresTxVersion is only a manifest declaration and does not constitute a gate: even if declared, that endpoint is planned as usual.
    @Test
    func declaredTxDependencyDoesNotBlockPlanning() {
        let set = releaseSet(id: "s1",
                             p4: p4Target("0.3.60", requiresTx: "1.1.0.200"),
                             rx: rxTarget("1.0.0.38", requiresTx: "1.1.0.200"))
        let plan = plan([set], reported: versions(tx: nil))
        guard case let .update(_, targets) = plan else {
            Issue.record("expected update, got \(plan)")
            return
        }
        #expect(targets.p4 != nil && targets.rx != nil)
    }
}
