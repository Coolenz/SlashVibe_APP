import Foundation
import SlashVibeDomain

// Token / audio snapshot types consumed by the embedded hardware display (CDC)
// and its projectors. Relocated out of the retired AgentMonitor module; these
// are display data, not agent-monitor state.

public enum QuotaAvailability: String, Sendable, Equatable, Codable {
    case available
    case unknown
    case error
}

public struct AgentQuotaStatus: Sendable, Equatable, Codable {
    public var availability: QuotaAvailability
    public var remainingValue: Double?
    public var unit: String?
    public var sourceLabel: String?
    public var updatedAt: Date?

    public init(
        availability: QuotaAvailability = .unknown,
        remainingValue: Double? = nil,
        unit: String? = nil,
        sourceLabel: String? = nil,
        updatedAt: Date? = nil
    ) {
        self.availability = availability
        self.remainingValue = remainingValue
        self.unit = unit
        self.sourceLabel = sourceLabel
        self.updatedAt = updatedAt
    }

    public static let unknown = AgentQuotaStatus()
}

public struct TokenAuditProviderSnapshot: Sendable, Equatable, Codable, Identifiable {
    public var id: AgentProvider { provider }
    public var provider: AgentProvider
    public var availability: QuotaAvailability
    public var isSelected: Bool
    public var sessionUsed: Int
    public var sessionBudget: Int
    public var dayUsed: Int
    public var dayBudget: Int

    public init(
        provider: AgentProvider,
        availability: QuotaAvailability = .unknown,
        isSelected: Bool = false,
        sessionUsed: Int = 0,
        sessionBudget: Int = 1,
        dayUsed: Int = 0,
        dayBudget: Int = 1
    ) {
        self.provider = provider
        self.availability = availability
        self.isSelected = isSelected
        self.sessionUsed = sessionUsed
        self.sessionBudget = max(1, sessionBudget)
        self.dayUsed = max(0, dayUsed)
        self.dayBudget = max(1, dayBudget)
    }
}

public struct TokenAuditSnapshot: Sendable, Equatable, Codable {
    public var providers: [TokenAuditProviderSnapshot]
    public var selectedIndex: Int?

    public init(
        providers: [TokenAuditProviderSnapshot],
        selectedIndex: Int? = nil
    ) {
        self.providers = providers
        self.selectedIndex = selectedIndex
    }
}

public enum TokenBillingKind: UInt8, Sendable, Equatable, Codable {
    case unknown = 0
    case fixed = 1
    case usage = 2
    case token = 3
}

public enum TokenProviderHealth: UInt8, Sendable, Equatable, Codable {
    case unknown = 0
    case healthy = 1
    case degraded = 2
    case error = 3
}

public struct TokenProviderMetricSnapshot: Sendable, Equatable, Codable, Identifiable {
    public var id: UInt64 { tokenID }
    public var tokenID: UInt64
    public var provider: AgentProvider
    public var name: String
    public var showsProviderIcon: Bool
    public var billingKind: TokenBillingKind
    public var health: TokenProviderHealth
    public var collapsedValue: Double
    public var expandedPrimaryValue: Double
    public var expandedSecondaryValue: Double
    public var unit: String
    public var dailyLimit: Double?
    public var monthlyLimit: Double?
    public var resetAt: Date?
    public var windowSeconds: Int?
    public var updatedAt: Date?
    public var isStale: Bool
    public var usesFallback: Bool
    public var dataSource: String

    public init(
        tokenID: UInt64,
        provider: AgentProvider,
        name: String,
        showsProviderIcon: Bool = true,
        billingKind: TokenBillingKind = .usage,
        health: TokenProviderHealth = .unknown,
        collapsedValue: Double,
        expandedPrimaryValue: Double,
        expandedSecondaryValue: Double,
        unit: String,
        dailyLimit: Double? = nil,
        monthlyLimit: Double? = nil,
        resetAt: Date? = nil,
        windowSeconds: Int? = nil,
        updatedAt: Date? = nil,
        isStale: Bool = false,
        usesFallback: Bool = true,
        dataSource: String
    ) {
        self.tokenID = tokenID
        self.provider = provider
        self.name = name
        self.showsProviderIcon = showsProviderIcon
        self.billingKind = billingKind
        self.health = health
        self.collapsedValue = collapsedValue
        self.expandedPrimaryValue = expandedPrimaryValue
        self.expandedSecondaryValue = expandedSecondaryValue
        self.unit = unit
        self.dailyLimit = dailyLimit
        self.monthlyLimit = monthlyLimit
        self.resetAt = resetAt
        self.windowSeconds = windowSeconds
        self.updatedAt = updatedAt
        self.isStale = isStale
        self.usesFallback = usesFallback
        self.dataSource = dataSource
    }

    private enum CodingKeys: String, CodingKey {
        case tokenID, provider, name, showsProviderIcon, billingKind, health
        case collapsedValue, expandedPrimaryValue, expandedSecondaryValue, unit
        case dailyLimit, monthlyLimit, resetAt, windowSeconds, updatedAt
        case isStale, usesFallback, dataSource
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tokenID = try values.decode(UInt64.self, forKey: .tokenID)
        provider = try values.decode(AgentProvider.self, forKey: .provider)
        name = try values.decode(String.self, forKey: .name)
        billingKind = try values.decode(TokenBillingKind.self, forKey: .billingKind)
        health = try values.decode(TokenProviderHealth.self, forKey: .health)
        collapsedValue = try values.decode(Double.self, forKey: .collapsedValue)
        expandedPrimaryValue = try values.decode(Double.self, forKey: .expandedPrimaryValue)
        expandedSecondaryValue = try values.decode(Double.self, forKey: .expandedSecondaryValue)
        unit = try values.decode(String.self, forKey: .unit)
        dailyLimit = try values.decodeIfPresent(Double.self, forKey: .dailyLimit)
        monthlyLimit = try values.decodeIfPresent(Double.self, forKey: .monthlyLimit)
        resetAt = try values.decodeIfPresent(Date.self, forKey: .resetAt)
        windowSeconds = try values.decodeIfPresent(Int.self, forKey: .windowSeconds)
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt)
        isStale = try values.decode(Bool.self, forKey: .isStale)
        usesFallback = try values.decode(Bool.self, forKey: .usesFallback)
        dataSource = try values.decode(String.self, forKey: .dataSource)
        showsProviderIcon = try values.decodeIfPresent(Bool.self, forKey: .showsProviderIcon) ?? true
    }
}

public struct TokenMetricsSnapshot: Sendable, Equatable, Codable {
    public var providers: [TokenProviderMetricSnapshot]
    public var selectedIndex: Int?

    public init(providers: [TokenProviderMetricSnapshot] = [], selectedIndex: Int? = nil) {
        self.providers = providers
        self.selectedIndex = selectedIndex
    }
}

public protocol TokenMetricsSnapshotSource: Sendable {
    func readSnapshot(now: Date) async throws -> TokenMetricsSnapshot
}

/// Push-based token metric source. Runtime quota providers publish changes on
/// their own cadence, so the embedded projection should not add another poller.
public protocol TokenMetricsStreamSource: Sendable {
    func makeTokenMetricsStream() async -> AsyncStream<TokenMetricsSnapshot>
}

public struct AudioWaveformSnapshot: Sendable, Equatable, Codable {
    public var levelBars: [UInt8]
    public var peak: UInt8
    public var recordingState: String
    public var subtitle: String
    public var capturedAt: Date
    public var taskID: UInt64?
    public var provider: AgentProvider?
    public var taskTitle: String?
    public var transcriptText: String?

    public init(
        levelBars: [UInt8] = [],
        peak: UInt8 = 0,
        recordingState: String = "",
        subtitle: String = "",
        capturedAt: Date = Date(),
        taskID: UInt64? = nil,
        provider: AgentProvider? = nil,
        taskTitle: String? = nil,
        transcriptText: String? = nil
    ) {
        self.levelBars = levelBars
        self.peak = peak
        self.recordingState = recordingState
        self.subtitle = subtitle
        self.capturedAt = capturedAt
        self.taskID = taskID
        self.provider = provider
        self.taskTitle = taskTitle
        self.transcriptText = transcriptText
    }
}
