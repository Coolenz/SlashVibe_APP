import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Sole source of truth for the home usage snapshot: resident consumer of the token DB-write pulse, publishes the monthly snapshot.
///
/// Its lifecycle hangs on the composition root (AppServices) and is independent of view lifecycle -- when the home view is destroyed and rebuilt midway,
/// the rebuilt model gets the latest snapshot at subscription and recovers its display, without relying on any view-side refresh loop staying alive.
@MainActor
public final class HomeStatsCoordinator: ObservableObject {
    private let store: any UsageStatsStore
    private let completions: AsyncStream<Void>
    private let clock: @Sendable () -> Date
    // The Application layer must not import Infrastructure: the log channel is injected by the composition root.
    private let log: @Sendable (String) -> Void
    private var consumptionTask: Task<Void, Never>?

    /// The most recent successfully read monthly snapshot; nil before the first successful read, and the UI shows placeholder values.
    @Published public private(set) var monthlyStats: MonthlyUsageStats?

    public init(
        store: any UsageStatsStore,
        completions: AsyncStream<Void>,
        clock: @escaping @Sendable () -> Date = { Date() },
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.store = store
        self.completions = completions
        self.clock = clock
        self.log = log
    }

    deinit {
        consumptionTask?.cancel()
    }

    public func start() {
        consumptionTask?.cancel()
        let completions = completions
        consumptionTask = Task { [weak self] in
            await self?.reload()
            for await _ in completions {
                guard !Task.isCancelled else { return }
                await self?.reload()
            }
        }
    }

    private func reload() async {
        let startedAt = Date()
        do {
            let stats = try await store.monthlyStats(at: clock())
            monthlyStats = stats
            log(
                "home stats published prompts=\(stats.promptCount) tokens=\(stats.tokenTotalCount) voiceSessions=\(stats.voiceSessionCount) elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1_000))"
            )
        } catch {
            log("home stats read failed error=\(error.localizedDescription)")
        }
    }
}
