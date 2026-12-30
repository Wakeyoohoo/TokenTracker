import Foundation

/// Unified usage data model returned by all providers
struct UsageData: Codable, Identifiable {
    var id: String { providerId }
    
    let providerId: String
    let providerName: String
    
    /// Token counts
    var inputTokens: Int64
    var outputTokens: Int64
    var totalTokens: Int64 { inputTokens + outputTokens }
    
    /// Cost in the provider's currency
    var cost: Double
    var currency: String  // "USD", "CNY", etc.
    
    /// Quota / balance info
    var totalQuota: Double?       // Total balance/quota amount
    var usedAmount: Double?       // Amount used
    var remainingBalance: Double? // Remaining balance
    var refreshExpiryTimestamp: TimeInterval? = nil  // Expiry unix timestamp (seconds)
    var weeklyRefreshExpiryTimestamp: TimeInterval? = nil  // Weekly reset expiry unix timestamp
    var weeklyRemainingPercent: Double? = nil // Independent MiniMax weekly window; nil means unavailable
    
    /// Computed usage percentage (0.0 ~ 1.0)
    var usagePercentage: Double? {
        guard let total = totalQuota, total > 0 else { return nil }
        if let used = usedAmount {
            return min(used / total, 1.0)
        }
        if let remaining = remainingBalance {
            return min(1.0 - (remaining / total), 1.0)
        }
        return nil
    }
    
    /// Per-model breakdown
    var modelBreakdown: [ModelUsage]
    
    /// When this data was fetched
    var fetchedAt: Date
    
    /// Error message if fetch failed
    var errorMessage: String?
    
    /// Raw unparsed JSON string response for debugging in the Settings UI
    var rawResponse: String?

    /// Subscription quota observations; independent from API tokens and money.
    var codexQuota: CodexQuotaSnapshot? = nil

    /// Per-account antigravity quotas; nil on the single-account direct agy path.
    var geminiAccounts: [GeminiAccountUsage]? = nil

    static func empty(providerId: String, providerName: String) -> UsageData {
        UsageData(
            providerId: providerId,
            providerName: providerName,
            inputTokens: 0,
            outputTokens: 0,
            cost: 0,
            currency: "USD",
            totalQuota: nil,
            usedAmount: nil,
            remainingBalance: nil,
            refreshExpiryTimestamp: nil,
            weeklyRefreshExpiryTimestamp: nil,
            modelBreakdown: [],
            fetchedAt: Date(),
            errorMessage: nil,
            rawResponse: nil
        )
    }
    
    static func error(providerId: String, providerName: String, message: String) -> UsageData {
        var data = empty(providerId: providerId, providerName: providerName)
        data.errorMessage = message
        return data
    }
}

/// Where a Codex quota observation came from.
enum CodexQuotaSource: String, Codable {
    case online
    case local
}

struct CodexQuotaSnapshot: Codable {
    var primary: CodexQuotaWindow?
    var secondary: CodexQuotaWindow?
    var observedAt: Date
    /// Missing on snapshots written before online lookup existed.
    var source: CodexQuotaSource? = nil

    var resolvedSource: CodexQuotaSource { source ?? .local }

    func sourceLabel(timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        formatter.timeZone = timeZone
        let origin = resolvedSource == .online ? "在线" : "本机快照"
        return "\(origin)（\(formatter.string(from: observedAt))）"
    }

    func isStale(at now: Date = Date()) -> Bool {
        now.timeIntervalSince(observedAt) > 15 * 60
            || [primary, secondary].compactMap { $0?.resetsAt }.contains { $0 <= now }
    }
}

struct CodexQuotaWindow: Codable {
    var usedPercent: Double
    var windowMinutes: Int?
    var resetsAt: Date?

    var remainingPercent: Double { max(0, 100 - usedPercent) }

    func label(fallback: String) -> String {
        guard let minutes = windowMinutes, minutes > 0 else { return fallback }
        if minutes % 1440 == 0 { return "\(minutes / 1440)天" }
        if minutes % 60 == 0 { return "\(minutes / 60)小时" }
        return "\(minutes)分钟"
    }

    func compactLabel(fallback: String) -> String {
        guard let minutes = windowMinutes, minutes > 0 else { return fallback }
        if minutes % 1440 == 0 { return "\(minutes / 1440)d" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }
}

struct ModelUsage: Codable, Identifiable {
    var id: String { modelName }

    let modelName: String
    var inputTokens: Int64
    var outputTokens: Int64
    var totalTokens: Int64 { inputTokens + outputTokens }
    var cost: Double
    var totalQuota: Double? // For model-specific quotas, like MiniMax
    var remainingQuota: Double? // Remaining quota for providers that expose model-level remains
    var refreshExpiryTimestamp: TimeInterval? = nil // Model-level expiry unix timestamp (seconds)
    var weeklyRefreshExpiryTimestamp: TimeInterval? = nil // Model-level weekly reset unix timestamp
    var weeklyRemainingPercent: Double? = nil
}

/// Where one antigravity account reading came from.
enum GeminiAccountSource: String, Codable {
    /// Direct `agy usage --output-format json` for the host's signed-in account.
    case agy
    /// `orca account list --json` reading; Orca refreshes it on its own schedule.
    case orca
}

/// One antigravity account's quota and where that reading came from.
struct GeminiAccountUsage: Codable, Identifiable {
    var id: String { accountId }

    let accountId: String
    let email: String?
    let isActive: Bool
    let isSelected: Bool
    /// Orca has no fresh reading for this account; cached rate limits are discarded.
    let isNotRead: Bool
    /// Observation time; direct agy readings use the fetch time.
    var updatedAt: Date? = nil
    let groups: [ModelUsage]
    /// Missing on readings built before direct agy reads; treated as Orca.
    var source: GeminiAccountSource? = nil

    var resolvedSource: GeminiAccountSource { source ?? .orca }

    var displayName: String {
        if let email, !email.isEmpty { return email }
        return String(accountId.prefix(8))
    }

    var isCurrent: Bool { isActive || isSelected }

    var primaryGroup: ModelUsage? {
        groups.first { $0.modelName == "Gemini Models" } ?? groups.first
    }

    var fiveHourRemainingPercent: Double? { primaryGroup?.remainingQuota }
    var weeklyRemainingPercent: Double? { primaryGroup?.weeklyRemainingPercent }
    var fiveHourReset: TimeInterval? { primaryGroup?.refreshExpiryTimestamp }
    var weeklyReset: TimeInterval? { primaryGroup?.weeklyRefreshExpiryTimestamp }

    func cacheLabel(timeZone: TimeZone = .current) -> String? {
        guard let updatedAt else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        formatter.timeZone = timeZone
        let time = formatter.string(from: updatedAt)
        return resolvedSource == .agy
            ? "直读 agy · 最后读取 \(time)"
            : "缓存读数 · 最后读取 \(time)"
    }
}

/// Two-line menu-bar column for one Gemini account.
struct StatusBarColumn: Equatable {
    let top: String
    let bottom: String
}

extension UsageData {
    /// Account whose Gemini Models windows drive the status item and top-level quota fields.
    var geminiPrimaryAccount: GeminiAccountUsage? {
        guard let accounts = geminiAccounts, !accounts.isEmpty else { return nil }
        return accounts.first { $0.isActive }
            ?? accounts.first { $0.isSelected }
            ?? accounts.first { !$0.isNotRead }
            ?? accounts.first
    }

    /// Two-line columns for accounts after the primary; capped at 1 so the menu bar shows at most two accounts.
    func geminiAccountColumns(limit: Int = 1) -> [StatusBarColumn] {
        guard let accounts = geminiAccounts, let primary = geminiPrimaryAccount else { return [] }
        func row(_ label: String, _ value: Double?) -> String {
            "\(label) " + (value.map { String(format: "%.0f%%", $0) } ?? "—")
        }
        return accounts.filter { $0.accountId != primary.accountId }.prefix(limit).map { account in
            StatusBarColumn(
                top: row("5h", account.fiveHourRemainingPercent),
                bottom: row("7d", account.weeklyRemainingPercent)
            )
        }
    }
}

/// Mutually exclusive load state for one provider.
enum ProviderLoadState: Equatable {
    case idle
    case reading
    case ok
    case failed(String)
}

/// What a provider card renders for one load state.
enum ProviderCardStatus: Equatable {
    case loading
    case fresh
    case stale(lastUpdated: Date)
    case unavailable(message: String)
}

enum ProviderLoadOutcome {
    case success(UsageData)
    case failure(String)
}

extension ProviderLoadState {
    /// Applies one fetch outcome. A failure keeps the previous payload so the card
    /// can report its age instead of showing a banner over data.
    static func apply(_ outcome: ProviderLoadOutcome,
                      for providerId: String,
                      states: inout [String: ProviderLoadState],
                      usage: inout [String: UsageData]) {
        switch outcome {
        case .success(let data):
            usage[providerId] = data
            states[providerId] = .ok
        case .failure(let message):
            states[providerId] = .failed(message)
        }
    }

    /// Failure and data never share a card: a failed load with a payload becomes
    /// `.stale`, only a failed load without one becomes `.unavailable`.
    static func cardStatus(_ providerId: String,
                           states: [String: ProviderLoadState],
                           usage: [String: UsageData]) -> ProviderCardStatus {
        let state = states[providerId] ?? .idle
        guard let data = usage[providerId] else {
            if case .failed(let message) = state { return .unavailable(message: message) }
            return .loading
        }
        if case .failed = state { return .stale(lastUpdated: data.fetchedAt) }
        return .fresh
    }
}
