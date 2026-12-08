import Foundation
import OSLog
import SlashVibeDomain

/// Persisted integration of Grok Bot: the engine's 3s tick reads the local cache once (`tick()`), treating each bot as a session
/// and its most recent conversation round as the current Turn handed to Agent Monitor.
///
/// - Discovery: cards are created only while Grok Bot is running (a cache record alone cannot prove a session is reachable); bots hidden/removed in the sidebar
///   and bots beyond the 24h window create no card; discovery carries a `grokbot://` deep-link anchor.
/// - Eviction: a tracked bot past the 24h window stops being tracked only while Grok Bot is running, with no event to the reduction
///   layer (the shared `PersistedSessionOwner` round, every 10s).
/// - Change detection: no re-parse if both the `.blob` file name + mtime + size fingerprint in the cache directory and the Grok Bot run state are unchanged.
/// - Format mismatch: this round is skipped as a whole (existing session cards are kept), logged by fixed category; the same cause is logged only once.
/// - Cache directory missing: treated as Grok Bot not installed or never used, tracked sessions are ended, and no error is raised. The
///   reader cannot tell an app update that moved the directory apart, so the end is logged with the number of bots it touched.
public actor GrokBotIngress: PersistedSessionOwner {

    public nonisolated let batches: AsyncStream<[AgentObservation]>
    private let continuation: AsyncStream<[AgentObservation]>.Continuation

    private struct Fingerprint: Equatable {
        let files: [String: String]?
        let guiRunning: Bool
    }

    private struct Tracked {
        var title: String
        var transcriptURL: URL?
        var lastActivityAt: Date?
        var turnKey: String?
        var reply: String?
        var completed: Bool
    }

    private let reader: GrokBotCacheReader
    private let appRunning: any AgentAppRunStateSource
    private let admission: SessionFreshnessPolicy
    private let clock: @Sendable () -> Date
    private let logger = Logger(subsystem: "com.slashvibe.desktop", category: "GrokBotIngress")

    private var tracked: [String: Tracked] = [:]
    /// Cache fingerprint and Grok Bot run state at the last successful read; the run state must be included too, otherwise if the cache is read first
    /// and Grok Bot starts later with the cache unchanged, the session would never be discovered.
    private var fingerprint: Fingerprint?
    private var lastLoggedFailure: String?
    private var isStarted = false
    private var isShutdown = false

    public init(
        reader: GrokBotCacheReader,
        appRunning: any AgentAppRunStateSource,
        admission: SessionFreshnessPolicy = SessionFreshnessPolicy(),
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        self.reader = reader
        self.appRunning = appRunning
        self.admission = admission
        self.clock = clock
        (batches, continuation) = AsyncStream.makeStream(of: [AgentObservation].self)
    }

    public func activate() async {
        if isShutdown {
            preconditionFailure("activate() after shutdown(): ingress has terminated and cannot be revived")
        }
        isStarted = true
        // Force one re-read after recovery: changes during deactivation were not observed.
        fingerprint = nil
    }

    public func deactivate() async {
        isStarted = false
    }

    public func shutdown() async {
        guard !isShutdown else { return }
        isShutdown = true
        isStarted = false
        continuation.finish()
    }

    // MARK: - Read tick

    public func tick() async {
        guard isStarted, !isShutdown else { return }
        let guiRunning = await appRunning.isRunning()
        let current = Fingerprint(files: currentFiles(), guiRunning: guiRunning)
        guard current != fingerprint else { return }
        let now = clock()
        let snapshot: GrokBotCacheSnapshot?
        do {
            snapshot = try reader.read()
        } catch {
            logFailure(error)
            return
        }
        guard let snapshot else {
            fingerprint = current
            endAll(now: now)
            return
        }
        var batch: [AgentObservation] = []
        var visible = Set<String>()
        var failed = false
        for row in snapshot.roster where !row.isOffSidebar {
            visible.insert(row.id)
            let transcriptURL = snapshot.transcripts[row.id]
            switch await SessionAdmission.decide(
                isTracked: tracked[row.id] != nil, agentProgramRunning: { guiRunning })
            {
            case .discover:
                // The roster row must also be inside the window; a missing activity time skips the row.
                guard admission.windowEligible(row.lastActivityAt, missing: .skip, now: now) else { continue }
                batch += discover(row, transcriptURL: transcriptURL, now: now)
            case .refreshTracked:
                batch += refresh(row, transcriptURL: transcriptURL, now: now)
            case .wait:
                continue
            }
            guard let transcriptURL, tracked[row.id] != nil else { continue }
            do {
                let entries = try reader.entries(at: transcriptURL)
                batch += turnObservations(botID: row.id, entries: entries, now: now)
            } catch {
                // Skip only this bot's turn; the session card and other bots update as usual.
                failed = true
                logFailure(error)
            }
        }
        for botID in tracked.keys where !visible.contains(botID) {
            batch.append(ended(botID: botID, now: now))
            tracked[botID] = nil
        }
        fingerprint = current
        if !failed { lastLoggedFailure = nil }
        if !batch.isEmpty { continuation.yield(batch) }
    }

    // MARK: - PersistedSessionOwner

    /// The gate of discovery and eviction (design/agents/grok-bot.md "Discovery"): Grok Bot is not running.
    public func isAgentProgramRunning() async -> Bool {
        await appRunning.isRunning()
    }

    /// Tracked bots. Empty while deactivated or terminated: the eviction round is registered globally by the engine and does not
    /// start or stop with the plane, and an empty set is what keeps that round idle and probe-free after the provider is turned off.
    public func trackedActivities() async -> [TrackedActivity] {
        guard isStarted, !isShutdown else { return [] }
        return tracked.map {
            TrackedActivity(sessionID: Self.sessionID($0.key), lastActivityAt: $0.value.lastActivityAt)
        }
    }

    /// Over-age stop: drop the bot from tracking. Nothing reaches the reduction layer (design/perception.md "Display formula");
    /// the shared eviction round decides which bots this is called for.
    public func stopTracking(_ sessionID: SessionID) async {
        tracked[sessionID.productSessionID] = nil
    }

    public func mappedRolloutFiles() async -> [SessionID: URL] {
        var files: [SessionID: URL] = [:]
        for (botID, entry) in tracked {
            if let url = entry.transcriptURL { files[Self.sessionID(botID)] = url }
        }
        return files
    }

    /// The sessions the liveness evidence of a round covers: every tracked session, including bots with no conversation cache yet,
    /// with the conversation file when one exists.
    public func livenessTargets() -> [LivenessProbeTarget] {
        tracked.map { LivenessProbeTarget(sessionID: Self.sessionID($0.key), recordURL: $0.value.transcriptURL) }
    }

    // MARK: - Observation generation

    private func discover(_ row: GrokBotRosterRow, transcriptURL: URL?, now: Date) -> [AgentObservation] {
        let title = Self.visibleText(row.name)
        tracked[row.id] = Tracked(title: title ?? "", transcriptURL: transcriptURL,
                                  lastActivityAt: row.lastActivityAt, turnKey: nil, reply: nil, completed: false)
        let claim = AgentPresenceClaim(
            sessionID: Self.sessionID(row.id),
            operability: .anchorable(.application(.grokBot(id: row.id))),
            descriptor: title.map { SessionDescriptorObservation(title: $0) },
            surface: .gui,
            occurredAt: row.lastActivityAt ?? now
        )
        return claim.persistedObservations(observedAt: now)
    }

    private func refresh(_ row: GrokBotRosterRow, transcriptURL: URL?, now: Date) -> [AgentObservation] {
        guard var entry = tracked[row.id] else { return [] }
        entry.transcriptURL = transcriptURL
        if let activity = row.lastActivityAt {
            entry.lastActivityAt = max(entry.lastActivityAt ?? activity, activity)
        }
        var batch: [AgentObservation] = []
        if let title = Self.visibleText(row.name), title != entry.title {
            entry.title = title
            batch.append(observation(row.id, at: now, now: now,
                                     .session(.descriptor(SessionDescriptorObservation(title: title)))))
        }
        tracked[row.id] = entry
        return batch
    }

    private func turnObservations(botID: String, entries: [GrokBotEntry], now: Date) -> [AgentObservation] {
        guard var entry = tracked[botID], let turn = GrokBotTurnProjection.latestTurn(entries) else { return [] }
        let at = turn.lastActivityAt ?? now
        if let activity = turn.lastActivityAt {
            entry.lastActivityAt = max(entry.lastActivityAt ?? activity, activity)
        }
        var batch: [AgentObservation] = []
        func turnEvent(_ observation: TurnObservation, at date: Date) {
            batch.append(self.observation(botID, at: date, now: now,
                                          .turn(turnKey: turn.turnKey, parentTurnKey: nil, observation: observation)))
        }
        if entry.turnKey != turn.turnKey {
            entry.turnKey = turn.turnKey
            entry.reply = nil
            entry.completed = false
            turnEvent(.started(TurnStartObservation(taskPrompt: Self.visibleText(turn.prompt))), at: turn.startedAt ?? at)
        }
        let reply = Self.replyText(turn)
        if let reply, reply != entry.reply {
            entry.reply = reply
            if case .working = turn.state {
                turnEvent(.progress(TurnProgressObservation(text: reply)), at: at)
            }
        }
        if !entry.completed, Self.isFinished(turn.state) {
            entry.completed = true
            turnEvent(.completed(TurnCompletionObservation(text: reply)), at: at)
        }
        tracked[botID] = entry
        return batch
    }

    private func endAll(now: Date) {
        guard !tracked.isEmpty else { return }
        let batch = tracked.keys.map { ended(botID: $0, now: now) }
        tracked.removeAll()
        logger.error("grok_cache_directory_missing ended=\(batch.count, privacy: .public)")
        continuation.yield(batch)
    }

    private func ended(botID: String, now: Date) -> AgentObservation {
        observation(botID, at: now, now: now, .session(.ended))
    }

    private func observation(_ botID: String, at: Date, now: Date, _ payload: AgentObservationPayload) -> AgentObservation {
        AgentObservation(sessionID: Self.sessionID(botID), occurredAt: at, observedAt: now,
                         evidence: .persistedRecord, payload: payload)
    }

    // MARK: - Helpers

    static func sessionID(_ botID: String) -> SessionID {
        SessionID(product: .grokBot, productSessionID: botID)
    }

    /// When a bot is waiting for the user to handle something (fill in a secret, confirm an email, fill a form), the turn also counts as ended: it shows as pending review on the device,
    /// and the reply text states what needs to be done. Agent Monitor has no type for "needs a human but has no specific question content".
    static func replyText(_ turn: GrokBotTurnSnapshot) -> String? {
        if case .needsInput(let kind, let label) = turn.state {
            let prefix = switch kind {
            case .secret: "Secret needed"
            case .emailOffer: "Email to confirm"
            case .userForm: "Form needed"
            case .widget: "Choose an option"
            case .connector: "Connect app"
            }
            return visibleText(label).map { "\(prefix): \($0)" } ?? prefix
        }
        return turn.latestReply.flatMap(visibleText)
    }

    static func isFinished(_ state: GrokBotTurnSnapshot.State) -> Bool {
        if case .working = state { return false }
        return true
    }

    static func visibleText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func currentFiles() -> [String: String]? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: reader.root, includingPropertiesForKeys: keys) else { return nil }
        var result: [String: String] = [:]
        for url in urls where url.pathExtension == "blob" {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? -1
            result[url.lastPathComponent] = "\(modified)/\(values?.fileSize ?? -1)"
        }
        return result
    }

    private func logFailure(_ error: GrokBotCacheError) {
        let reason: String = switch error {
        case .formatMismatch(let detail): detail
        }
        guard reason != lastLoggedFailure else { return }
        lastLoggedFailure = reason
        logger.error("grok_cache_format_mismatch reason=\(reason, privacy: .public)")
    }
}
