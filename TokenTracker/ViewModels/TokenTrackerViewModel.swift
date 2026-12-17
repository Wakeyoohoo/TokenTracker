import Foundation
import SwiftUI
import Combine
import ServiceManagement
import os

/// Main view model that manages all providers and usage data
@MainActor
final class TokenTrackerViewModel: ObservableObject {
    @Published var providers: [ProviderConfig] = []
    @Published var usageData: [String: UsageData] = [:]  // keyed by provider id
    @Published var isRefreshing = false
    @Published var isPopoverVisible = false
    @Published var lastRefreshTime: Date?
    @Published var showSettings = false
    @Published var showAddProvider = false
    /// Non-nil when a Keychain migration or write failed; the message never contains key values.
    @Published var storageWarning: String?
    /// Mutually exclusive per-provider load state; a success clears an earlier failure.
    @Published private(set) var providerStates: [String: ProviderLoadState] = [:]
    
    private var lastRefreshAttempt = Date.distantPast
    /// Polling interval in seconds
    @AppStorage("pollingInterval") var pollingInterval: TimeInterval = 300  // 5 minutes
    @AppStorage("launchAtLogin") var launchAtLogin: Bool = false
    @AppStorage("showStatusBar") var showStatusBar: Bool = true {
        didSet {
            onShowStatusBarChanged?(showStatusBar)
        }
    }

    /// Callback for status bar visibility changes (set by AppDelegate)
    var onShowStatusBarChanged: ((Bool) -> Void)?

    private var pollingTimer: Timer?
    private var credentialLoadTask: Task<Void, Never>?
    private let registry = ProviderRegistry.shared
    private let configManager = ConfigFileManager.shared
    private let credentialLogger = Logger(subsystem: "com.tokentracker", category: "Credentials")

    /// Per-provider deadline for Keychain reads. The environment override exists so
    /// the degraded path can be exercised without breaking the real login keychain.
    static let defaultCredentialTimeout: TimeInterval = 5
    static let credentialTimeoutMessage = "凭据读取超时，用量暂不可用"

    static var credentialTimeout: TimeInterval {
        guard let raw = ProcessInfo.processInfo.environment["TOKENTRACKER_KEYCHAIN_TIMEOUT"],
              let seconds = TimeInterval(raw) else { return defaultCredentialTimeout }
        return max(0, seconds)
    }
    
    // MARK: - Computed
    
    var enabledProviders: [ProviderConfig] {
        providers.filter { $0.isEnabled }
    }

    /// Providers that are enabled AND showInStatusBar is true
    var statusBarProviders: [ProviderConfig] {
        providers.filter { $0.isEnabled && $0.showInStatusBar }
    }

    var totalCost: Double {
        enabledProviders.compactMap { usageData[$0.id]?.cost }.reduce(0, +)
    }
    
    var totalTokens: Int64 {
        enabledProviders.compactMap { usageData[$0.id]?.totalTokens }.reduce(0, +)
    }
    
    var statusBarMetrics: [StatusBarMetric] {
        statusBarProviders.prefix(4).map { config in
            let usage = usageData[config.id]
            if let snapshot = usage?.codexQuota {
                let stale = snapshot.isStale()
                func row(_ window: CodexQuotaWindow?, fallback: String) -> String {
                    guard let window = window else { return "\(fallback) —" }
                    let label = window.compactLabel(fallback: fallback)
                    return "\(stale ? "~" : "")\(label) \(Int(window.remainingPercent.rounded()))%"
                }
                return StatusBarMetric(config: config,
                                       top: row(snapshot.primary, fallback: "短"),
                                       bottom: row(snapshot.secondary, fallback: "长"),
                                       isDimmed: stale || isLoadFailed(config.id) || usage?.errorMessage != nil)
            }
            guard let usage = usage else {
                return StatusBarMetric(config: config, top: "—", bottom: "—", isDimmed: true)
            }
            if config.providerType == .miniMax,
               usage.currency == "Percent" || (!usage.modelBreakdown.isEmpty && usage.modelBreakdown.allSatisfy { $0.totalQuota == 100 }) {
                let remaining = usage.remainingBalance ?? usage.usagePercentage.map { (1 - $0) * 100 }
                func row(_ label: String, _ value: Double?) -> String {
                    "\(label) " + (value.map { String(format: "%.0f%%", $0) } ?? "—")
                }
                return StatusBarMetric(config: config, top: row("5h", remaining),
                                       bottom: row("7d", usage.weeklyRemainingPercent),
                                       isDimmed: isLoadFailed(config.id) || usage.errorMessage != nil)
            }
            let value = menuBarPrimaryValue(for: usage)
            let percentage = usage.usagePercentage.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
            return StatusBarMetric(config: config, top: value.isEmpty ? "—" : value,
                                   bottom: percentage,
                                   isDimmed: (isLoadFailed(config.id) || usage.errorMessage != nil)
                                       && value.isEmpty && usage.usagePercentage == nil)
        }
    }

    func cardStatus(for providerId: String) -> ProviderCardStatus {
        ProviderLoadState.cardStatus(providerId, states: providerStates, usage: usageData)
    }

    private func isLoadFailed(_ providerId: String) -> Bool {
        if case .failed = providerStates[providerId] ?? .idle { return true }
        return false
    }

    /// Full provider names are retained for tooltips and VoiceOver.
    var menuBarTitle: String {
        let rows = statusBarMetrics.map { metric in
            "\(metric.config.displayName): \(metric.top) / \(metric.bottom)\(metric.isDimmed ? "（快照过期或数据不可用）" : "")"
        }
        return rows.isEmpty ? "TokenTracker" : rows.joined(separator: "\n")
    }

    private func menuBarPrimaryValue(for usage: UsageData) -> String {
        if let remaining = usage.remainingBalance {
            return menuBarCompactValue(remaining, currency: usage.currency)
        }
        if let total = usage.totalQuota {
            return menuBarCompactValue(total, currency: usage.currency)
        }
        if usage.cost > 0 { return menuBarCompactValue(usage.cost, currency: usage.currency) }
        if usage.totalTokens > 0 { return usage.totalTokens.formattedTokens.lowercased() }
        return ""
    }

    private func menuBarCompactValue(_ value: Double, currency: String) -> String {
        let trimmedCurrency = currency.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCurrency = !trimmedCurrency.isEmpty
            && trimmedCurrency != "Tokens"
            && trimmedCurrency != "Percent"
            && !trimmedCurrency.contains("单位")
            && !trimmedCurrency.contains("额度")

        if isCurrency {
            let symbol: String
            switch trimmedCurrency.uppercased() {
            case "USD": symbol = "$"
            case "CNY", "RMB": symbol = "¥"
            case "EUR": symbol = "€"
            case "GBP": symbol = "£"
            default: symbol = ""
            }
            return symbol + compactDecimal(value)
        }

        return Double(max(value, 0)).formattedQuotaValue.lowercased()
    }

    private func compactDecimal(_ value: Double) -> String {
        if value >= 100 {
            return "\(Int(value.rounded()))"
        }

        let text = String(format: "%.1f", value)
        if text.hasSuffix(".0") {
            return String(text.dropLast(2))
        }
        return text
    }

    static let shared = TokenTrackerViewModel()
    
    private init() {
        // No Keychain work here: the App body may build this object before the
        // status item exists. Credentials load from startCredentialLoad().
        loadProviders()
        syncLaunchAtLoginStatus()
    }

    // MARK: - Provider Management

    func loadProviders() {
        // Start with built-in providers
        var allConfigs = ProviderRegistry.builtInConfigs

        // Load saved state (enabled/disabled, status bar visibility)
        for i in 0..<allConfigs.count {
            let id = allConfigs[i].id
            allConfigs[i].isEnabled = UserDefaults.standard.bool(forKey: "provider_\(id)_enabled")
            // showInStatusBar defaults to true, only override if explicitly saved
            if UserDefaults.standard.object(forKey: "provider_\(id)_showInStatusBar") != nil {
                allConfigs[i].showInStatusBar = UserDefaults.standard.bool(forKey: "provider_\(id)_showInStatusBar")
            }
        }

        // Load custom providers from config files
        let customProviders = configManager.loadCustomProviders()
        for var custom in customProviders {
            custom.isEnabled = UserDefaults.standard.bool(forKey: "provider_\(custom.id)_enabled")
            if UserDefaults.standard.object(forKey: "provider_\(custom.id)_showInStatusBar") != nil {
                custom.showInStatusBar = UserDefaults.standard.bool(forKey: "provider_\(custom.id)_showInStatusBar")
            }
            allConfigs.append(custom)
        }

        providers = allConfigs
    }

    /// Loads every provider's secret off the main thread. Called by the app delegate
    /// only after the status item exists, so a stuck Keychain cannot hide the icon.
    func startCredentialLoad() {
        guard credentialLoadTask == nil else { return }
        credentialLoadTask = Task { [weak self] in
            await self?.loadCredentials()
        }
    }

    private func loadCredentials() async {
        let store = SecretStore.shared
        let timeout = Self.credentialTimeout
        let embeddedKeys = Dictionary(
            providers
                .filter { $0.providerType == .custom && !$0.apiKey.isEmpty }
                .map { ($0.id, $0.apiKey) },
            uniquingKeysWith: { first, _ in first })

        async let migration = store.migrateLegacyDefaults(timeout: timeout)

        var outcomes: [(String, SecretReadOutcome)] = []
        await withTaskGroup(of: (String, SecretReadOutcome).self) { group in
            for config in providers where config.providerType != .codexLocal {
                group.addTask {
                    (config.id, await store.read(for: config.id, timeout: timeout))
                }
            }
            for await outcome in group { outcomes.append(outcome) }
        }

        if let failures = await migration {
            storageWarning = failures.isEmpty ? nil
                : "有 \(failures.count) 个 API Key 未能迁移到 Keychain，旧值已保留：\(failures.joined(separator: "、"))"
        } else {
            storageWarning = "钥匙串读取超时，旧密钥暂未迁移。"
        }
        applyCredentialOutcomes(outcomes, embeddedKeys: embeddedKeys)
    }

    private func applyCredentialOutcomes(
        _ outcomes: [(String, SecretReadOutcome)],
        embeddedKeys: [String: String]
    ) {
        var timeouts = Set<String>()
        var needsFetch: [ProviderConfig] = []

        for (id, outcome) in outcomes {
            guard let index = providers.firstIndex(where: { $0.id == id }) else { continue }
            switch outcome {
            case .timedOut:
                // A config file that still embeds its key can run without the Keychain.
                if providers[index].apiKey.isEmpty { timeouts.insert(id) }
            case .value(let value):
                if let value, !value.isEmpty {
                    providers[index].apiKey = value
                    if providers[index].isEnabled { needsFetch.append(providers[index]) }
                }
                if let embedded = embeddedKeys[id] {
                    persistEmbeddedKey(embedded, for: providers[index], keychainHasValue: value != nil)
                }
            }
        }

        if !timeouts.isEmpty {
            credentialLogger.info("Keychain read timed out for \(timeouts.count) provider(s)")
            // A fetch that already succeeded outranks a late keychain deadline.
            for id in timeouts where providerStates[id] != ProviderLoadState.ok {
                ProviderLoadState.apply(.failure(Self.credentialTimeoutMessage), for: id,
                                        states: &providerStates, usage: &usageData)
            }
        }
        // The initial poll may have run before these secrets arrived.
        for provider in needsFetch {
            Task { await fetchUsage(for: provider) }
        }
    }

    /// Scrubs the plaintext key from a legacy custom-provider file once the Keychain
    /// holds it. Left on disk when the Keychain write fails.
    private func persistEmbeddedKey(_ key: String, for config: ProviderConfig, keychainHasValue: Bool) {
        var config = config
        config.apiKey = ""
        Task.detached(priority: .utility) {
            let stored = keychainHasValue || ((try? SecretStore.shared.save(key, for: config.id)) != nil)
            guard stored else { return }
            try? ConfigFileManager.shared.saveCustomProvider(config)
        }
    }
    
    func saveProvider(_ config: ProviderConfig) {
        // Keys go to the Keychain only; a failed write leaves the previous value in place.
        if config.providerType != .codexLocal {
            do {
                if config.apiKey.isEmpty {
                    try SecretStore.shared.delete(for: config.id)
                } else {
                    try SecretStore.shared.save(config.apiKey, for: config.id)
                }
                storageWarning = nil
            } catch {
                reportStorageFailure(error)
            }
        }
        
        // Save enabled state
        UserDefaults.standard.set(config.isEnabled, forKey: "provider_\(config.id)_enabled")

        // Save status bar visibility
        UserDefaults.standard.set(config.showInStatusBar, forKey: "provider_\(config.id)_showInStatusBar")

        // Update in-memory list
        if let index = providers.firstIndex(where: { $0.id == config.id }) {
            providers[index] = config
        }
    }
    
    private func reportStorageFailure(_ error: Error) {
        storageWarning = "API Key 保存到 Keychain 失败：\(error.localizedDescription)"
    }

    func addCustomProvider(_ config: ProviderConfig) {
        do {
            try configManager.saveCustomProvider(config)
            var saved = config
            saved.isBuiltIn = false
            providers.append(saved)
            saveProvider(saved)
        } catch {
            print("Failed to save custom provider: \(error)")
        }
    }
    
    func deleteProvider(_ config: ProviderConfig) {
        guard !config.isBuiltIn else { return }
        configManager.deleteCustomProvider(id: config.id)
        do {
            try SecretStore.shared.delete(for: config.id)
        } catch {
            reportStorageFailure(error)
        }
        UserDefaults.standard.removeObject(forKey: "provider_\(config.id)_enabled")
        providers.removeAll { $0.id == config.id }
        usageData.removeValue(forKey: config.id)
        providerStates.removeValue(forKey: config.id)
    }
    
    func toggleProvider(_ config: ProviderConfig) {
        guard let index = providers.firstIndex(where: { $0.id == config.id }) else { return }
        providers[index].isEnabled.toggle()
        UserDefaults.standard.set(providers[index].isEnabled, forKey: "provider_\(config.id)_enabled")

        if providers[index].isEnabled {
            Task { await fetchUsage(for: providers[index]) }
        }
    }

    func toggleShowInStatusBar(_ config: ProviderConfig) {
        guard let index = providers.firstIndex(where: { $0.id == config.id }) else { return }
        providers[index].showInStatusBar.toggle()
        UserDefaults.standard.set(providers[index].showInStatusBar, forKey: "provider_\(config.id)_showInStatusBar")
    }

    func setAllProvidersEnabled(_ enabled: Bool) {
        var didChange = false
        for index in providers.indices {
            if providers[index].isEnabled != enabled {
                providers[index].isEnabled = enabled
                UserDefaults.standard.set(enabled, forKey: "provider_\(providers[index].id)_enabled")
                didChange = true
            }
        }

        if enabled && didChange {
            Task { await refreshAll() }
        }
    }
    
    // MARK: - Data Fetching
    
    func refreshAll() async {
        // Throttle refreshes: skip if a refresh was recently attempted or is in progress
        let now = Date()
        guard !isRefreshing && now.timeIntervalSince(lastRefreshAttempt) > 10 else {
            return
        }

        lastRefreshAttempt = now
        isRefreshing = true
        for provider in enabledProviders {
            providerStates[provider.id] = .reading
        }

        var results: [(String, ProviderLoadOutcome)] = []
        await withTaskGroup(of: (String, ProviderLoadOutcome).self) { group in
            for provider in enabledProviders {
                group.addTask { [weak self] in
                    let result = await self?.fetchUsageResult(for: provider)
                        ?? .failure("Refresh failed")
                    return (provider.id, result)
                }
            }

            for await outcome in group {
                results.append(outcome)
            }
        }

        for (id, result) in results {
            ProviderLoadState.apply(result, for: id, states: &providerStates, usage: &usageData)
        }
        lastRefreshTime = Date()
        isRefreshing = false
    }

    /// Returns the outcome without touching published state, so the caller picks
    /// when a stale payload is replaced.
    private func fetchUsageResult(for config: ProviderConfig) async -> ProviderLoadOutcome {
        do {
            return .success(try await registry.fetchUsage(for: config))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Public fetch method for single provider refresh
    func fetchUsage(for config: ProviderConfig) async {
        providerStates[config.id] = .reading
        let result = await fetchUsageResult(for: config)
        ProviderLoadState.apply(result, for: config.id, states: &providerStates, usage: &usageData)
    }
    
    // MARK: - Polling
    
    func startPolling() {
        stopPolling()
        
        // Initial fetch
        Task { await refreshAll() }
        
        // Set up timer
        pollingTimer = Timer.scheduledTimer(withTimeInterval: pollingInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshAll()
            }
        }
    }
    
    func stopPolling() {
        pollingTimer?.invalidate()
        pollingTimer = nil
    }
    
    func updatePollingInterval(_ interval: TimeInterval) {
        pollingInterval = interval
        if pollingTimer != nil {
            startPolling()  // Restart with new interval
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = enabled
        } catch {
            // Revert to actual system state on failure.
            launchAtLogin = SMAppService.mainApp.status == .enabled
            print("Failed to update launch at login: \(error)")
        }
    }

    func syncLaunchAtLoginStatus() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
    
    /// Available polling intervals
    static let pollingIntervals: [(String, TimeInterval)] = [
        ("1 分钟", 60),
        ("5 分钟", 300),
        ("15 分钟", 900),
        ("30 分钟", 1800),
        ("1 小时", 3600),
    ]
}
