import Foundation
import SlashVibeDomain

/// Stream-replicating distribution of one microphone source (ADR 0008 decision 4): the subscription source of truth is in DeviceMicAccessCoordinator,
/// and this distributor only consumes the roster in its snapshot that subscribes to this source — a non-empty roster edge starts capture, an empty edge stops it. The capture input
/// is already in the subscription format (16 kHz mono S16LE), the read task drains the capture stream at full speed, and the pump takes chunks from the merge cell: when the pump is held up by a submission,
/// the cell keeps only the latest chunk (stale means dropped), and backlog does not propagate back to the capture stream. The pump accumulates 20 ms downstream frames and submits them
/// subscriber by subscriber to the connection service (plugin-link-v1 "audio channel · delivery principles"); the connection service applies in-flight admission to each connection
/// separately, and a slowly-reading connection only drops its own stale frames, without slowing the pump and the other subscribers.
public actor DeviceMicStreamFanout {
    /// Bytes of one downstream frame: 20 ms × the subscription format. Frames are accumulated by byte count, independent of the capture chunk length.
    private static let frameByteCount =
        20 * DeviceMicAudioFormat.linear16Mono16k.sampleRate / 1000
            * DeviceMicAudioFormat.linear16Mono16k.channels * 2

    private let origin: DeviceMicOrigin
    private let micAccess: DeviceMicAccessCoordinator
    private let linkServer: any DevicePluginLinkServerPort
    private let audioInputSource: any AudioInputSource
    private let logHandler: @Sendable (String, LogLevel) -> Void
    private var pluginIDs: [String] = []
    /// Frame accumulation remainder: bytes of 16 kHz PCM samples short of one frame. An array is used: after a frame copy is handed out the Data's
    /// storage is shared, and slicing it empty then clearing it in place would trigger a runtime trap.
    private var pcmRemainder: [UInt8] = []
    /// The merge cell at the pump entry: keeps at most 1 chunk, with a new chunk displacing the un-taken old one.
    private let newestPCM: AsyncStream<Data>.Continuation
    private let newestPCMStream: AsyncStream<Data>
    private var observeTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?

    public init(
        origin: DeviceMicOrigin,
        micAccess: DeviceMicAccessCoordinator,
        linkServer: any DevicePluginLinkServerPort,
        audioInputSource: any AudioInputSource,
        logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.origin = origin
        self.micAccess = micAccess
        self.linkServer = linkServer
        self.audioInputSource = audioInputSource
        self.logHandler = logHandler
        (newestPCMStream, newestPCM) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Subscribe to snapshots and start the resident distribution pump. Capture start/stop edges are driven by snapshots: when start fails, the subscriptions to this source terminate
    /// as source-unavailable, and the plugin resubscribing produces a new edge to retry.
    public func start() async {
        guard observeTask == nil, pumpTask == nil else { return }
        let micAccess = self.micAccess
        observeTask = Task { [weak self] in
            let snapshots = await micAccess.makeSnapshotStream()
            for await snapshot in snapshots {
                guard let self else { return }
                await self.applySnapshot(snapshot)
            }
        }
        pumpTask = Task { [weak self] in
            await self?.runPump()
        }
    }

    private func applySnapshot(_ snapshot: DeviceMicAccessSnapshot) async {
        let ids = snapshot.listeners.filter { $0.origin == origin }.map(\.pluginID)
        let wasIdle = pluginIDs.isEmpty
        pluginIDs = ids
        if ids.isEmpty {
            // The remainder does not cross subscription generations: a new subscriber does not receive audio from before its subscription.
            pcmRemainder.removeAll(keepingCapacity: true)
        }
        if wasIdle && !ids.isEmpty {
            await startCapture()
        } else if !wasIdle && ids.isEmpty {
            await stopCapture()
        }
    }

    /// A start failure only leaves a trace and terminates the subscriptions to this source: the plugin has already received subscribed, and only the termination notification tells it to resubscribe.
    private func startCapture() async {
        do {
            let stream = try await audioInputSource.startCapture()
            let newestPCM = self.newestPCM
            captureTask = Task { [weak self] () async in
                var failure: Error?
                do {
                    for try await chunk in stream {
                        newestPCM.yield(chunk.data)
                    }
                } catch {
                    failure = error
                }
                await self?.captureStreamEnded(failure)
            }
        } catch {
            logHandler("micFanout capture start failed origin=\(origin.rawValue): \(error)", .error)
            await micAccess.endAll(origin: origin, reason: origin.unavailableReason)
        }
    }

    private func stopCapture() async {
        captureTask?.cancel()
        captureTask = nil
        await audioInputSource.stopCapture()
    }

    /// The capture stream ends while subscribers still exist: if interrupted by an audio configuration change, terminate as interrupted, otherwise terminate as this source
    /// unavailable. After termination, the plugin resubscribing restarts capture.
    private func captureStreamEnded(_ error: Error?) async {
        guard !Task.isCancelled else { return }
        let reason: DeviceMicReason =
            (error as? AudioInputCaptureError) == .interruptedByConfigurationChange
            ? .interrupted
            : origin.unavailableReason
        logHandler(
            "micFanout capture ended origin=\(origin.rawValue) reason=\(reason.rawValue) error=\(error.map { String(describing: $0) } ?? "none")",
            .warning)
        await micAccess.endAll(origin: origin, reason: reason)
    }

    private func runPump() async {
        for await pcm in newestPCMStream {
            if Task.isCancelled { return }
            guard !pluginIDs.isEmpty else { continue }
            pcmRemainder.append(contentsOf: pcm)
            while pcmRemainder.count >= Self.frameByteCount {
                let frame = Data(pcmRemainder.prefix(Self.frameByteCount))
                pcmRemainder.removeFirst(Self.frameByteCount)
                for id in pluginIDs {
                    await linkServer.sendMicAudio(frame, to: id)
                }
            }
        }
    }
}
