import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

@MainActor
enum UsageStatsComposition {
    struct Bundle {
        let store: any UsageStatsStore
        let providerTokenUsageReader: any ProviderTokenUsageSource
    }

    /// The sole writer of token rows is `SessionTokenUsageTracker` (a read-layer consumer,
    /// assembled inside `AgentMonitorComposition` — it needs the tail pools and the manifest sources);
    /// `HomeStatsCoordinator` is created by `AppDependencies` after the tracker.
    static func make(database: AppSQLiteDatabase) -> Bundle {
        let store = SQLiteUsageStatsStore(database: database)
        return Bundle(
            store: store,
            providerTokenUsageReader: store
        )
    }
}
