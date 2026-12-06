import Foundation
import SlashVibeDomain

/// Plugin output buffer: consumes whole-line stdout/stderr events from process hosting (the pipe must be drained continuously,
/// since a full pipe blocks the plugin process) and keeps a fixed-length ring buffer per plugin. The change stream carries only a "changed" signal,
/// and the subscriber pulls the full buffer after waking — the buffer is bounded, so pulling the full buffer has no gaps and avoids incremental reconciliation. In-memory semantics: kept across plugin
/// start/stop, cleared on host exit, never written to disk (ADR 0007 decision 10).
public actor DevicePluginLogBuffer {
    /// Per-plugin retained line cap: beyond the limit the oldest lines are dropped.
    private let capacityPerPlugin: Int
    private var linesByPlugin: [String: [DevicePluginLogLine]] = [:]
    private var changeContinuations: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var outputTask: Task<Void, Never>?
    /// Set by `discardAll`: the host has exited, and every later write is refused. Writers reach this actor from tasks nobody waits for
    /// (the output consumer, the host notes of process management), so a clear alone cannot promise an empty buffer.
    private var isDiscarded = false

    public init(capacityPerPlugin: Int = 1000) {
        self.capacityPerPlugin = capacityPerPlugin
    }

    /// Start consuming process output events; idempotent on repeated calls.
    public func start(_ events: AsyncStream<DevicePluginOutputEvent>) {
        guard outputTask == nil else { return }
        outputTask = Task { [weak self] in
            for await event in events {
                await self?.append(event)
            }
        }
    }

    public func makeChangeStream() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            changeContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeChangeContinuation(id) }
            }
        }
    }

    public func lines(_ pluginID: String) -> [DevicePluginLogLine] {
        linesByPlugin[pluginID] ?? []
    }

    /// Host-side events (launch failure reason, exit code, forced termination, stop/restart): share the same buffer as plugin output,
    /// and plugin authors can see them under "Output" on the management page and in the full log.
    public func appendHostNote(_ pluginID: String, _ text: String) {
        append(DevicePluginOutputEvent(pluginID: pluginID, stream: .standardError, lines: [text]))
    }

    /// Only clears the buffer and does not touch the process: output after clearing enters the buffer as usual.
    public func clear(_ pluginID: String) {
        guard linesByPlugin.removeValue(forKey: pluginID) != nil else { return }
        notifyChange()
    }

    /// Clears all buffers on host exit and refuses every later write: once it returns the buffer stays empty.
    public func discardAll() {
        isDiscarded = true
        guard !linesByPlugin.isEmpty else { return }
        linesByPlugin.removeAll()
        notifyChange()
    }

    private func removeChangeContinuation(_ id: UUID) {
        changeContinuations.removeValue(forKey: id)
    }

    private func append(_ event: DevicePluginOutputEvent) {
        guard !isDiscarded else { return }
        var lines = linesByPlugin[event.pluginID] ?? []
        lines.append(contentsOf: event.lines.map {
            DevicePluginLogLine(text: $0, isError: event.stream == .standardError)
        })
        if lines.count > capacityPerPlugin {
            lines.removeFirst(lines.count - capacityPerPlugin)
        }
        linesByPlugin[event.pluginID] = lines
        notifyChange()
    }

    private func notifyChange() {
        for continuation in changeContinuations.values {
            continuation.yield(())
        }
    }
}
