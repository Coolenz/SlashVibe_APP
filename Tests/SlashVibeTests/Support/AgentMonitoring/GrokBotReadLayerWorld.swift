import Foundation
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Shared assembly of the Grok Bot read-layer test world: a synthetic cache in the Grok Bot 1.2.3 shape, read by the real ingress
/// through the engine's 3s `grok.cache` tick (`tick()`). The desktop app is `app`.
final class GrokBotReadLayerWorld: @unchecked Sendable {
    static let account = "sand.client.slice.account.test-user"
    static let now = Date(timeIntervalSince1970: 1_795_000_000)
    static let nowMillis = 1_795_000_000_000

    let root: URL
    let app: MutableAppRunning
    let ingress: GrokBotIngress
    private let batches: BatchLog
    private let pump: Task<Void, Never>
    private var writes = 0

    init(running: Bool) throws {
        let batchLog = BatchLog()
        batches = batchLog
        root = FileManager.default.temporaryDirectory.appendingPathComponent("grok-ingress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        app = MutableAppRunning(running)
        // Explicit 24h window: the default admission window in Debug builds is 7 days.
        ingress = GrokBotIngress(reader: GrokBotCacheReader(root: root), appRunning: app,
                                 admission: SessionFreshnessPolicy(recentWindow: 24 * 3_600),
                                 clock: { GrokBotReadLayerWorld.now })
        let stream = ingress.batches
        pump = Task {
            for await batch in stream {
                await batchLog.append(batch)
            }
        }
    }

    deinit {
        pump.cancel()
    }

    // MARK: - Driving surface

    /// The engine's 3s `grok.cache` tick.
    func tick() async {
        await ingress.tick()
    }

    /// Waits for the next batch the ingress yields.
    func nextBatch() async -> [AgentObservation]? {
        await batches.next()
    }

    /// True when no batch reaches the reduction layer within the quiet period.
    func yieldsNothing() async -> Bool {
        await batches.staysEmpty()
    }

    /// Waits for the pipeline to settle, then takes every batch that arrived.
    func drainBatches() async -> [[AgentObservation]] {
        await batches.takeAll()
    }

    func teardown() async {
        await ingress.shutdown()
    }

    // MARK: - Fixtures

    func writeRoster(_ rows: [[String: Any]]) throws {
        try writeBlob("\(Self.account).roster.last-roster", version: 4, value: ["rows": rows])
    }

    func writeTranscript(_ botID: String, _ entries: [[String: Any]]) throws {
        try writeBlob("\(Self.account).transcript.replicas.\(botID)", version: 1, value: ["entries": entries])
    }

    /// Each write appends an incrementing padding field so the file size changes (mtime may stay the same within one second).
    func writeBlob(_ key: String, version: Int, value: [String: Any]) throws {
        writes += 1
        let object: [String: Any] = ["schemaVersion": version, "value": value,
                                     "pad": String(repeating: "x", count: writes)]
        try JSONSerialization.data(withJSONObject: object)
            .write(to: root.appendingPathComponent(Self.blobName(key)))
    }

    static func row(_ id: String, name: String, activityMillis: Int = nowMillis - 60_000,
                    extra: [String: Any] = [:]) -> [String: Any] {
        var row: [String: Any] = ["id": id, "name": name, "lastActivityAt": activityMillis]
        row.merge(extra) { $1 }
        return row
    }

    static func user(_ request: String, seq: Int, text: String = "hi") -> [String: Any] {
        ["kind": "message", "role": "user", "content": text, "requestId": request, "seq": seq, "timestampMs": seq * 1000]
    }

    static func reply(_ request: String, seq: Int, text: String = "ok") -> [String: Any] {
        ["kind": "send-message", "requestId": request, "seq": seq, "timestampMs": seq * 1000,
         "message": ["type": "text", "content": text]]
    }

    static func blobName(_ key: String) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var bits = 0, buffer = 0, out = ""
        for byte in Array(key.utf8) {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[(buffer >> bits) & 31])
            }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out + ".blob"
    }

    /// Collects the ingress's single-consumer stream, so a test can wait for the next batch or assert that none arrives.
    private actor BatchLog {
        private var buffered: [[AgentObservation]] = []
        private var waiters: [CheckedContinuation<[AgentObservation], Never>] = []

        func append(_ batch: [AgentObservation]) {
            if waiters.isEmpty {
                buffered.append(batch)
            } else {
                waiters.removeFirst().resume(returning: batch)
            }
        }

        func next() async -> [AgentObservation]? {
            if !buffered.isEmpty { return buffered.removeFirst() }
            return await withCheckedContinuation { waiters.append($0) }
        }

        func staysEmpty(quietMilliseconds: Int = 200) async -> Bool {
            try? await Task.sleep(for: .milliseconds(quietMilliseconds))
            return buffered.isEmpty
        }

        func takeAll(quietMilliseconds: Int = 150) async -> [[AgentObservation]] {
            var last = -1
            // wait-exempt: a reader over a quiet period: the batches once none has arrived for `quietMilliseconds`.
            while buffered.count != last {
                last = buffered.count
                try? await Task.sleep(for: .milliseconds(quietMilliseconds))
            }
            let taken = buffered
            buffered = []
            return taken
        }
    }
}

extension GrokBotReadLayerWorld: IngressWorld {

    /// Grok Bot running is the agent program (design/agents/grok-bot.md "Discovery").
    func setAgentProgramRunning(_ running: Bool) async {
        app.running = running
    }

    func addSecondSession() async throws {
        try writeRoster([
            Self.row(IngressWorlds.firstSessionID, name: "first"),
            Self.row(IngressWorlds.secondSessionID, name: "second"),
        ])
    }

    func reconcile() async {
        await tick()
    }

    func trackedSessionIDs() async -> Set<String> {
        Set(await ingress.livenessTargets().map(\.sessionID.productSessionID))
    }
}
