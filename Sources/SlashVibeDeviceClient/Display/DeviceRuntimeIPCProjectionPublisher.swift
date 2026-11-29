import Foundation
import OSLog
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Consumes the device's snapshot results and hands them to the publisher; it cancels the consume task when released.
private final class SnapshotResultPump: @unchecked Sendable {
    private let task: Task<Void, Never>

    init(
        results: AsyncStream<DisplaySnapshotResult>,
        deliver: @escaping @Sendable (DisplaySnapshotResult) async -> Void
    ) {
        task = Task {
            for await delivery in results {
                await deliver(delivery)
            }
        }
    }

    deinit {
        task.cancel()
    }
}

struct DeviceRuntimeIPCProjectionMetricsSummary: Sendable, Equatable {
    var sampleCount: Int
    var fullCount: Int
    var deltaCount: Int
    var noChangeCount: Int
    var payloadBytesTotal: Int
    var payloadBytesMaximum: Int
    var frameCountTotal: Int
    var frameCountMaximum: Int
}

struct DeviceRuntimeIPCProjectionMetrics: Sendable {
    private static let sampleCapacity = 32
    private static let reportingIntervalNanoseconds: UInt64 = 60_000_000_000

    private var firstSampleUptimeNanoseconds: UInt64?
    private var summary = DeviceRuntimeIPCProjectionMetricsSummary(
        sampleCount: 0,
        fullCount: 0,
        deltaCount: 0,
        noChangeCount: 0,
        payloadBytesTotal: 0,
        payloadBytesMaximum: 0,
        frameCountTotal: 0,
        frameCountMaximum: 0
    )

    mutating func record(
        kind: USBSnapshotTransactionMode?,
        payloadByteCount: Int,
        frameCount: Int,
        nowUptimeNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) -> DeviceRuntimeIPCProjectionMetricsSummary? {
        if firstSampleUptimeNanoseconds == nil {
            firstSampleUptimeNanoseconds = nowUptimeNanoseconds
        }
        summary.sampleCount += 1
        switch kind {
        case .full: summary.fullCount += 1
        case .delta: summary.deltaCount += 1
        case nil: summary.noChangeCount += 1
        }
        summary.payloadBytesTotal += max(0, payloadByteCount)
        summary.payloadBytesMaximum = max(summary.payloadBytesMaximum, payloadByteCount)
        summary.frameCountTotal += max(0, frameCount)
        summary.frameCountMaximum = max(summary.frameCountMaximum, frameCount)

        let elapsed = nowUptimeNanoseconds &- (firstSampleUptimeNanoseconds ?? nowUptimeNanoseconds)
        guard summary.sampleCount >= Self.sampleCapacity
                || elapsed >= Self.reportingIntervalNanoseconds else {
            return nil
        }
        let completed = summary
        self = Self()
        return completed
    }
}

/// Publisher of dashboard snapshots: only one is in flight at a time, the latest pending content is saved, and the confirmed baseline advances by device result.
/// There is no acknowledgment timer. Only when new content is to be sent while the previous one is still unconfirmed is it resent once as is under the original snapshot number;
/// a missing acknowledgment alone does not trigger a full resend or reconnect.
/// The Mac side of "Session state sync" in the firmware repo's USB communication refactoring doc (`docs/` folder of the firmware repo).
public actor DeviceRuntimeIPCProjectionPublisher: DisplayProjectionPort {
    private static let logger = Logger(
        subsystem: "com.slashvibe.desktop",
        category: "screenProjection"
    )
    private static let primaryScreen = LogicalEndpointID(rawValue: "primary-screen")

    /// A snapshot handed to the link that has not yet received a device result.
    private struct InFlight {
        let generation: EndpointBindingGeneration
        let transaction: USBSnapshotTransaction
        let frames: [ScreenPacketFrame]
        let envelope: DisplayProjectionEnvelope
        let context: CDCProjectionContext
        var hasBeenResent = false
    }

    /// The registered outcome: either an in-flight snapshot waiting to be written out, or a receipt with nothing to write.
    private enum Registration {
        case flight(InFlight)
        case receipt(DisplayProjectionReceipt)
    }

    private let transport: any DisplayProjectionTransport
    private let diagnostic: @Sendable (String, [String: String]) -> Void
    /// Snapshot transaction chain: the baseline the device has confirmed, and the snapshot number incrementing from 1 within the current binding (resends reuse the original number).
    private var chain = USBSnapshotTransactionChain()
    /// Commit notification stream. It is read-only, and subscribing does not pass through the actor's isolation domain.
    public nonisolated let commits: AsyncStream<DisplayProjectionCommit>
    private let commitContinuation: AsyncStream<DisplayProjectionCommit>.Continuation
    private var resultPump: SnapshotResultPump?

    private var bindingGeneration: EndpointBindingGeneration?
    private var inFlight: InFlight?
    private var pending: DisplayProjectionEnvelope?
    /// After the same content is rejected by the device as illegal data, retry with just one more new attempt.
    private var invalidPayloadRetriesLeft = 1
    /// Content given up on (with sequence number and time removed). No further attempts until the content changes.
    private var givenUpContent: DisplaySnapshot?
    private var taskProjectionMetrics = DeviceRuntimeIPCProjectionMetrics()
    public init(
        transport: any DisplayProjectionTransport,
        diagnostic: @escaping @Sendable (String, [String: String]) -> Void = { _, _ in }
    ) {
        self.transport = transport
        self.diagnostic = diagnostic
        (commits, commitContinuation) = AsyncStream.makeStream(of: DisplayProjectionCommit.self)
    }

    public func publish(_ envelope: DisplayProjectionEnvelope) async -> DisplayProjectionReceipt {
        guard envelope.target == Self.primaryScreen else { return .rejected }
        if resultPump == nil {
            // Consumption of device results starts only on the first publish: before that there is no in-flight snapshot, so results have nothing to correspond to.
            resultPump = SnapshotResultPump(results: transport.snapshotResults) { [weak self] in
                await self?.settle($0)
            }
        }
        if bindingGeneration != envelope.bindingGeneration {
            // When the binding changes, everything the device side remembered before is void, and the next one starts from a full snapshot.
            bindingGeneration = envelope.bindingGeneration
            inFlight = nil
            pending = nil
            chain.restart()
            invalidPayloadRetriesLeft = 1
            givenUpContent = nil
        }
        if let givenUp = givenUpContent {
            // What the device gave up on is this content: no further attempts until it changes, and when it changes counting restarts.
            guard Self.contentComparable(envelope.snapshot) != givenUp else { return .unchanged }
            givenUpContent = nil
            invalidPayloadRetriesLeft = 1
        }
        if inFlight != nil {
            pending = envelope
            return await resendIfNeeded()
        }
        switch register(envelope) {
        case .flight(let flight): return await send(flight)
        case .receipt(let receipt): return receipt
        }
    }

    // MARK: - Sending

    /// Encode `envelope` and register it as in flight; the caller completes the write afterward. There is no in-flight snapshot at call time.
    private func register(_ envelope: DisplayProjectionEnvelope) -> Registration {
        precondition(inFlight == nil)
        guard let context = transport.currentProjectionContext(
            expectedGeneration: envelope.bindingGeneration
        ) else {
            return .receipt(transport.hasCurrentProjectionBinding ? .superseded : .unavailable)
        }
        let transaction: USBSnapshotTransaction
        do {
            guard case .transaction(let made) = try chain.makeTransaction(
                for: envelope.snapshot,
                taskCapacity: context.deviceInfo.taskCapacity
            ) else {
                recordTaskProjection(kind: nil, payloadByteCount: 0, frameCount: 0)
                recordQuotaReceipt(envelope, state: chain.acknowledged, receipt: "unchanged_previously_applied")
                return .receipt(.unchanged)
            }
            transaction = made
        } catch {
            givenUpContent = Self.contentComparable(envelope.snapshot)
            Self.logger.error(
                "Display snapshot cannot be encoded sequence=\(envelope.snapshot.sequence) reason=\(String(describing: error), privacy: .public)")
            return .receipt(.rejected)
        }
        givenUpContent = nil
        let frames = USBSnapshotFragmenter.makeFrames(for: transaction)
        let flight = InFlight(
            generation: envelope.bindingGeneration,
            transaction: transaction,
            frames: frames,
            envelope: envelope,
            context: context)
        inFlight = flight
        recordTaskProjection(
            kind: transaction.mode,
            payloadByteCount: transaction.payload.count,
            frameCount: frames.count)
        recordQuotaReceipt(envelope, state: transaction.resultingState, receipt: "submitted")
        return .flight(flight)
    }

    /// Write out the registered in-flight snapshot. The actor is reentrant during the write, so this one may have already settled; only when it is still in flight is it handled by receipt.
    private func send(_ flight: InFlight) async -> DisplayProjectionReceipt {
        let receipt = await transport.publishProjection(flight.frames, context: flight.context)
        guard isCurrent(flight) else { return .submitted }
        switch receipt {
        case .submitted, .unchanged:
            return .submitted
        case .superseded, .unavailable, .rejected, .screenUnavailable:
            inFlight = nil
            return receipt
        }
    }

    /// When an in-flight snapshot exists, new content is registered only as the latest pending; the same one is resent once as is, with the same snapshot number and the same fragment.
    /// When the device recognizes a retransmission, it only resends the acknowledgment.
    private func resendIfNeeded() async -> DisplayProjectionReceipt {
        guard let flight = inFlight, !flight.hasBeenResent else { return .submitted }
        let receipt = await transport.publishProjection(flight.frames, context: flight.context)
        if receipt == .submitted, isCurrent(flight) { inFlight?.hasBeenResent = true }
        return receipt
    }

    /// Replace the pending content with `envelope` and register it as in flight. There is no in-flight snapshot at call time.
    private func replacePending(with envelope: DisplayProjectionEnvelope) -> InFlight? {
        pending = nil
        if case .flight(let flight) = register(envelope) { return flight }
        return nil
    }

    private func isCurrent(_ flight: InFlight) -> Bool {
        inFlight?.transaction.snapshotNumber == flight.transaction.snapshotNumber
            && inFlight?.generation == flight.generation
    }

    // MARK: - Device results

    private func settle(_ delivery: DisplaySnapshotResult) async {
        guard let flight = inFlight,
              flight.generation == delivery.bindingGeneration,
              flight.transaction.snapshotNumber == delivery.result.snapshotNumber else { return }
        let sequence = flight.envelope.snapshot.sequence
        switch delivery.result.outcome {
        case .committed(let version, let digest, _):
            guard version == flight.transaction.targetVersion,
                  digest == flight.transaction.resultDigest else {
                // It does not correspond to the in-flight one: this one is still unconfirmed and stays in flight awaiting a real result.
                Self.logger.fault(
                    "Snapshot result does not match the in-flight transaction sequence=\(sequence) snapshot=\(flight.transaction.snapshotNumber) version=\(version) expected=\(flight.transaction.targetVersion)")
                return
            }
            inFlight = nil
            await committed(flight)
        case .rejected(let reason):
            inFlight = nil
            let reasonText = String(reason)
            recordQuotaReceipt(flight.envelope, state: chain.acknowledged, receipt: "rejected_\(reasonText)")
            diagnostic("snapshot.rejected", [
                "sequence": String(sequence),
                "snapshot": String(flight.transaction.snapshotNumber),
                "reason": reasonText,
            ])
            Self.logger.error(
                "Display snapshot rejected by device sequence=\(sequence) snapshot=\(flight.transaction.snapshotNumber) reason=\(reasonText, privacy: .public)")
            // Handle first, then notify: publishes arriving after the notification see the handled state, and are queued after the re-registered one.
            let followUp = recover(flight, reason: reason)
            commitContinuation.yield(.rejected(sequence: sequence, reason: reason))
            if let next = followUp { _ = await send(next) }
        }
    }

    private func committed(_ flight: InFlight) async {
        let hadTokenMetrics = chain.acknowledged?.tokenMetrics
        chain.acknowledge(flight.transaction)
        invalidPayloadRetriesLeft = 1
        recordQuotaReceipt(flight.envelope, state: flight.transaction.resultingState, receipt: "applied")
        if hadTokenMetrics != flight.transaction.resultingState.tokenMetrics {
            let providers = (flight.envelope.snapshot.taskBoard?.tokenMetrics
                ?? flight.envelope.snapshot.tokenMetrics)?.providers ?? []
            for metric in providers.prefix(2) where metric.billingKind == .fixed {
                Self.logger.debug(
                    "HostLink account quota applied provider=\(String(describing: metric.provider), privacy: .public) seq=\(flight.envelope.snapshot.sequence) primary_remaining=\(metric.expandedPrimaryValue) secondary_remaining=\(metric.expandedSecondaryValue) health=\(String(describing: metric.health), privacy: .public) stale=\(metric.isStale)")
            }
        }
        // Register the pending one first, then notify: publishes arriving after the notification are queued behind it and do not jump ahead of it.
        let followUp = takePending()
        commitContinuation.yield(
            .applied(sequence: flight.envelope.snapshot.sequence, snapshot: flight.envelope.snapshot))
        if let next = followUp { _ = await send(next) }
    }

    /// Handling after rejection; returns the next one that needs to be written out. The device keeps the state of the last commit, so apart from a baseline mismatch, the confirmed baseline remains valid.
    private func recover(_ flight: InFlight, reason: UInt8) -> InFlight? {
        let latest = pending ?? flight.envelope
        switch reason {
        case USBSnapshotRejectReason.baselineMismatch:
            // The state the device kept is no longer trustworthy: clear the baseline, and send the latest content as a full snapshot to rebuild.
            chain.dropBaseline()
            return replacePending(with: latest)
        case USBSnapshotRejectReason.invalidPayload where invalidPayloadRetriesLeft > 0:
            // The device's internal lock timeout also returns this reason; it is a transient fault, so start one more new attempt with the latest content.
            invalidPayloadRetriesLeft -= 1
            return replacePending(with: latest)
        default:
            // Give up only on the rejected one; content queued behind it that has not yet been sent is attempted as usual.
            givenUpContent = Self.contentComparable(flight.envelope.snapshot)
            return takePending()
        }
    }

    /// Register the latest pending content as in flight. There is no in-flight snapshot at call time.
    private func takePending() -> InFlight? {
        guard let next = pending else { return nil }
        return replacePending(with: next)
    }

    // MARK: - Diagnostics

    private func recordQuotaReceipt(
        _ envelope: DisplayProjectionEnvelope,
        state: USBSnapshotState?,
        receipt: String
    ) {
        let providers = (envelope.snapshot.taskBoard?.tokenMetrics ?? envelope.snapshot.tokenMetrics)?.providers ?? []
        var fields = [
            "sequence": String(envelope.snapshot.sequence),
            "receipt": receipt,
            "same_binding": String(bindingGeneration == envelope.bindingGeneration),
            "encoded_slots": String(state == nil ? 0 : min(providers.count, 2)),
        ]
        for (index, metric) in providers.prefix(2).enumerated() {
            fields["slot_\(index)"] = "\(metric.provider.rawValue):\(metric.billingKind.rawValue)"
            fields["icon_\(index)"] = String(metric.showsProviderIcon)
            fields["primary_\(index)"] = String(metric.expandedPrimaryValue)
            fields["secondary_\(index)"] = String(metric.expandedSecondaryValue)
        }
        diagnostic("wire.receipt", fields)
    }

    private func recordTaskProjection(
        kind: USBSnapshotTransactionMode?,
        payloadByteCount: Int,
        frameCount: Int
    ) {
        guard let summary = taskProjectionMetrics.record(
            kind: kind,
            payloadByteCount: payloadByteCount,
            frameCount: frameCount
        ) else { return }
        Self.logger.notice(
            "HostLink task projection aggregate samples=\(summary.sampleCount) full=\(summary.fullCount) delta=\(summary.deltaCount) no_change=\(summary.noChangeCount) payload_bytes_total=\(summary.payloadBytesTotal) payload_bytes_max=\(summary.payloadBytesMaximum) frames_total=\(summary.frameCountTotal) frames_max=\(summary.frameCountMaximum)")
    }

    /// Remove the sequence number and time that do not go on the wire, keeping only the fields that determine the on-wire body; the content the device gave up on uses it to judge whether it changed.
    private static func contentComparable(_ snapshot: DisplaySnapshot) -> DisplaySnapshot {
        var comparable = snapshot
        comparable.sequence = 0
        comparable.generatedAt = .distantPast
        if var taskBoard = comparable.taskBoard {
            taskBoard.generatedAt = .distantPast
            if var boardMetrics = taskBoard.tokenMetrics {
                boardMetrics.providers = boardMetrics.providers.map { provider in
                    var provider = provider
                    provider.updatedAt = nil
                    return provider
                }
                taskBoard.tokenMetrics = boardMetrics
            }
            comparable.taskBoard = taskBoard
        }
        if var metrics = comparable.tokenMetrics {
            metrics.providers = metrics.providers.map { provider in
                var provider = provider
                provider.updatedAt = nil
                return provider
            }
            comparable.tokenMetrics = metrics
        }
        if var waveform = comparable.waveform {
            waveform.levelBars = []
            waveform.peak = 0
            waveform.capturedAt = .distantPast
            comparable.waveform = waveform
        }
        return comparable
    }
}
