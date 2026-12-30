import Foundation
import CoreFoundation

/// Reads antigravity subscription quotas directly from `agy usage`, using Orca's
/// account list for the account roster and as the fallback when agy fails.
struct GeminiProvider: UsageProvider {
    static var providerType: ProviderType { .gemini }
    static let fetchTimeout: TimeInterval = 30
    static let orcaTimeout: TimeInterval = 10

    typealias CommandRunner = (TimeInterval) async throws -> Data
    private let orcaRunner: CommandRunner
    private let agyRunner: CommandRunner

    init(orcaRunner: @escaping CommandRunner = GeminiProvider.runOrcaAccountList,
         agyRunner: @escaping CommandRunner = GeminiProvider.runAgyUsage) {
        self.orcaRunner = orcaRunner
        self.agyRunner = agyRunner
    }

    func fetchUsage(config: ProviderConfig) async throws -> UsageData {
        if config.endpointConfig != nil {
            return try await CustomProvider().fetchUsage(config: config)
        }
        let now = Date()
        let direct: UsageData
        do {
            let data = try await agyRunner(Self.fetchTimeout)
            direct = try Self.parseUsage(config: config, data: data, now: now)
        } catch {
            if let orcaData = try? await orcaRunner(Self.orcaTimeout),
               let usage = Self.parseOrcaUsage(config: config, data: orcaData, now: now) {
                return usage
            }
            throw error
        }
        // Orca only supplies the roster and non-active accounts; the active account keeps the direct reading.
        if let orcaData = try? await orcaRunner(Self.orcaTimeout),
           let merged = Self.mergeDirectUsage(config: config, direct: direct, orcaData: orcaData, now: now) {
            return merged
        }
        return direct
    }

    /// Replaces the active Orca account with the fresh agy reading; other accounts stay Orca cache.
    static func mergeDirectUsage(config: ProviderConfig, direct: UsageData, orcaData: Data, now: Date) -> UsageData? {
        guard let orca = parseOrcaUsage(config: config, data: orcaData, now: now),
              var accounts = orca.geminiAccounts,
              let index = accounts.firstIndex(where: { $0.isActive })
                ?? accounts.firstIndex(where: { $0.isSelected }) else { return nil }
        let existing = accounts[index]
        accounts[index] = GeminiAccountUsage(
            accountId: existing.accountId,
            email: existing.email,
            isActive: existing.isActive,
            isSelected: existing.isSelected,
            isNotRead: direct.modelBreakdown.isEmpty,
            updatedAt: now,
            groups: direct.modelBreakdown,
            source: .agy
        )
        var usage = direct
        usage.geminiAccounts = accounts
        // The card renders per-account groups instead of the flat model details list.
        usage.modelBreakdown = []
        usage.fetchedAt = now
        return usage
    }

    /// Returns nil when Orca has no usable antigravity accounts.
    static func parseOrcaUsage(config: ProviderConfig, data: Data, now: Date) -> UsageData? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["ok"] as? Bool != false,
              let result = root["result"] as? [String: Any],
              let rateLimits = result["rateLimits"] as? [String: Any] else { return nil }

        let inactiveEntries = rateLimits["inactiveAntigravityReads"] as? [[String: Any]] ?? []
        var inactiveIds = Set<String>()
        for entry in inactiveEntries {
            if let id = entry["accountId"] as? String, !id.isEmpty { inactiveIds.insert(id) }
        }
        let rawAccounts = rateLimits["antigravityAccounts"] as? [[String: Any]] ?? []
        var accounts = rawAccounts.compactMap { parseOrcaAccount($0) }
        let knownIds = Set(accounts.map(\.accountId))
        for id in inactiveIds where !knownIds.contains(id) {
            accounts.append(GeminiAccountUsage(accountId: id, email: nil, isActive: false,
                                               isSelected: false, isNotRead: true, groups: [],
                                               source: .orca))
        }
        guard !accounts.isEmpty else { return nil }

        var usage = UsageData.empty(providerId: config.id, providerName: config.displayName)
        usage.currency = "Percent"
        usage.totalQuota = 100
        usage.geminiAccounts = accounts
        if let primary = usage.geminiPrimaryAccount {
            usage.remainingBalance = primary.fiveHourRemainingPercent
            usage.usedAmount = primary.fiveHourRemainingPercent.map { 100 - $0 }
            usage.refreshExpiryTimestamp = primary.fiveHourReset
            usage.weeklyRemainingPercent = primary.weeklyRemainingPercent
            usage.weeklyRefreshExpiryTimestamp = primary.weeklyReset
        }
        usage.fetchedAt = now
        return usage
    }

    private static func parseOrcaAccount(_ raw: [String: Any]) -> GeminiAccountUsage? {
        guard let accountId = raw["accountId"] as? String, !accountId.isEmpty else { return nil }
        let email = (raw["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rateLimits = raw["rateLimits"] as? [String: Any]
        let statusOK = rateLimits?["status"] as? String == "ok"
        var groups = statusOK ? parseOrcaGroups(rateLimits?["buckets"] as? [[String: Any]] ?? []) : []
        if statusOK, groups.isEmpty, let group = sessionWeeklyGroup(rateLimits) {
            groups = [group]
        }
        // antigravityAccounts.rateLimits wins over inactiveAntigravityReads; the placeholder is
        // only for a missing or non-ok reading.
        let readable = statusOK && !groups.isEmpty
        return GeminiAccountUsage(
            accountId: accountId,
            email: email?.isEmpty == false ? email : nil,
            isActive: raw["active"] as? Bool ?? false,
            isSelected: raw["selected"] as? Bool ?? false,
            isNotRead: !readable,
            updatedAt: orcaTimestamp(rateLimits?["updatedAt"]).map { Date(timeIntervalSince1970: $0) },
            groups: readable ? groups : [],
            source: .orca
        )
    }

    /// Settings-only accounts may expose just session/weekly; keep them readable as one group.
    private static func sessionWeeklyGroup(_ rateLimits: [String: Any]?) -> ModelUsage? {
        let fiveHour = quotaReading(rateLimits?["session"])
        let weekly = quotaReading(rateLimits?["weekly"])
        guard fiveHour != nil || weekly != nil else { return nil }
        return ModelUsage(
            modelName: "Gemini Models",
            inputTokens: 0,
            outputTokens: 0,
            cost: 0,
            totalQuota: 100,
            remainingQuota: fiveHour?.remaining,
            refreshExpiryTimestamp: fiveHour?.reset,
            weeklyRefreshExpiryTimestamp: weekly?.reset,
            weeklyRemainingPercent: weekly?.remaining
        )
    }

    private static func quotaReading(_ window: Any?) -> (remaining: Double, reset: TimeInterval?)? {
        guard let window = window as? [String: Any],
              let used = number(window["usedPercent"]), (0...100).contains(used) else { return nil }
        return (100 - used, orcaTimestamp(window["resetsAt"]))
    }

    private static func parseOrcaGroups(_ buckets: [[String: Any]]) -> [ModelUsage] {
        var order: [String] = []
        var readings: [String: OrcaGroupReading] = [:]
        for bucket in buckets {
            guard let group = bucket["group"] as? String, !group.isEmpty,
                  let used = number(bucket["usedPercent"]), (0...100).contains(used),
                  let window = orcaWindow(bucket) else { continue }
            let reading = (remaining: 100 - used, reset: orcaTimestamp(bucket["resetsAt"]))
            if readings[group] == nil {
                order.append(group)
                readings[group] = OrcaGroupReading()
            }
            switch window {
            case .fiveHour: readings[group]?.fiveHour = reading
            case .weekly: readings[group]?.weekly = reading
            }
        }
        return order.compactMap { name in
            guard let reading = readings[name], reading.fiveHour != nil || reading.weekly != nil else { return nil }
            return ModelUsage(
                modelName: name,
                inputTokens: 0,
                outputTokens: 0,
                cost: 0,
                totalQuota: 100,
                remainingQuota: reading.fiveHour?.remaining,
                refreshExpiryTimestamp: reading.fiveHour?.reset,
                weeklyRefreshExpiryTimestamp: reading.weekly?.reset,
                weeklyRemainingPercent: reading.weekly?.remaining
            )
        }
    }

    private struct OrcaGroupReading {
        var fiveHour: (remaining: Double, reset: TimeInterval?)?
        var weekly: (remaining: Double, reset: TimeInterval?)?
    }

    private enum QuotaWindow { case fiveHour, weekly }

    private static func orcaWindow(_ bucket: [String: Any]) -> QuotaWindow? {
        if let minutes = number(bucket["windowMinutes"]) {
            if minutes == 300 { return .fiveHour }
            if minutes == 10080 { return .weekly }
        }
        guard let id = bucket["id"] as? String else { return nil }
        if id.hasSuffix("-5h") { return .fiveHour }
        if id.hasSuffix("-weekly") { return .weekly }
        return nil
    }

    /// Orca reports reset times in milliseconds; agy uses seconds.
    private static func orcaTimestamp(_ value: Any?) -> TimeInterval? {
        guard let milliseconds = number(value), milliseconds > 0 else { return nil }
        return milliseconds / 1000
    }

    static func parseUsage(config: ProviderConfig, data: Data, now: Date) throws -> UsageData {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["status"] as? String == "SUCCESS",
              let command = root["command"] as? [String: Any],
              let commandData = command["data"] as? [String: Any],
              let rawGroups = commandData["groups"] as? [[String: Any]] else {
            throw noData("agy 未返回有效额度，请确认已登录并使用支持 usage 的版本")
        }

        let models = rawGroups.compactMap(parseGroup)
        guard !models.isEmpty else { throw noData("agy 未返回模型额度") }
        let primary = models.first { $0.modelName == "Gemini Models" } ?? models[0]

        var usage = UsageData.empty(providerId: config.id, providerName: config.displayName)
        usage.currency = "Percent"
        usage.totalQuota = 100
        usage.remainingBalance = primary.remainingQuota
        usage.usedAmount = primary.remainingQuota.map { 100 - $0 }
        usage.refreshExpiryTimestamp = primary.refreshExpiryTimestamp
        usage.weeklyRemainingPercent = primary.weeklyRemainingPercent
        usage.weeklyRefreshExpiryTimestamp = primary.weeklyRefreshExpiryTimestamp
        usage.modelBreakdown = models
        usage.fetchedAt = now
        usage.rawResponse = root["response"] as? String
        return usage
    }

    private static func parseGroup(_ group: [String: Any]) -> ModelUsage? {
        guard let name = group["name"] as? String, !name.isEmpty,
              let buckets = group["buckets"] as? [[String: Any]] else { return nil }
        var fiveHour: (remaining: Double, reset: TimeInterval?)?
        var weekly: (remaining: Double, reset: TimeInterval?)?
        for bucket in buckets {
            guard let remaining = number(bucket["remaining_fraction"]), (0...1).contains(remaining) else { continue }
            let value = remaining * 100
            let reset = (bucket["reset_time"] as? String).flatMap(parseISODate)?.timeIntervalSince1970
            switch bucket["window"] as? String {
            case "5h": fiveHour = (value, reset)
            case "weekly": weekly = (value, reset)
            default: continue
            }
        }
        guard fiveHour != nil || weekly != nil else { return nil }
        return ModelUsage(
            modelName: name,
            inputTokens: 0,
            outputTokens: 0,
            cost: 0,
            totalQuota: 100,
            remainingQuota: fiveHour?.remaining,
            refreshExpiryTimestamp: fiveHour?.reset,
            weeklyRefreshExpiryTimestamp: weekly?.reset,
            weeklyRemainingPercent: weekly?.remaining
        )
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func parseISODate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private static func noData(_ detail: String) -> ProviderError {
        .unsupported("无数据：\(detail)")
    }

    private static func runOrcaAccountList(timeout: TimeInterval) async throws -> Data {
        let home = NSHomeDirectory()
        let environment = commandEnvironment(
            extraPaths: ["/Applications/Orca.app/Contents/Resources/bin",
                         "\(home)/Applications/Orca.app/Contents/Resources/bin"])
        return try await runProcess(
            arguments: ["orca", "account", "list", "--json"],
            environment: environment,
            timeout: timeout,
            launchFailure: "无法启动 orca",
            failure: { timedOut, stderr in
                if timedOut { return "orca account list 超时" }
                return stderr.isEmpty ? "orca account list 失败" : stderr
            }
        )
    }

    private static func runAgyUsage(timeout: TimeInterval) async throws -> Data {
        let environment = commandEnvironment(
            extraPaths: [],
            extra: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"]
        )
        return try await runProcess(
            arguments: ["agy", "usage", "--output-format", "json"],
            environment: environment,
            timeout: timeout,
            launchFailure: "无法启动 agy，请确认已安装",
            failure: { timedOut, stderr in
                if timedOut { return "agy 取数超时" }
                return stderr.isEmpty ? "agy usage 失败，请确认已登录并升级 agy" : stderr
            }
        )
    }

    private static func commandEnvironment(extraPaths: [String], extra: [String: String] = [:]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let existingPath = environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        environment["PATH"] = (existingPath + extraPaths + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])
            .reduce(into: [String]()) { result, path in
                if !result.contains(path) { result.append(path) }
            }
            .joined(separator: ":")
        for (key, value) in extra { environment[key] = value }
        return environment
    }

    private static func runProcess(arguments: [String],
                                   environment: [String: String],
                                   timeout: TimeInterval,
                                   launchFailure: String,
                                   failure: @escaping (_ timedOut: Bool, _ stderr: String) -> String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            let stdout = Pipe()
            let stderr = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr
            process.environment = environment

            let timeoutItem = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            process.terminationHandler = { process in
                timeoutItem.cancel()
                let output = stdout.fileHandleForReading.readDataToEndOfFile()
                let errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
                let timedOut = process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGTERM
                if timedOut || process.terminationStatus != 0 {
                    let detail = String(data: errorOutput, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    continuation.resume(throwing: noData(failure(timedOut, detail)))
                } else {
                    continuation.resume(returning: output)
                }
            }
            do {
                try process.run()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
            } catch {
                timeoutItem.cancel()
                process.terminationHandler = nil
                continuation.resume(throwing: noData(launchFailure))
            }
        }
    }
}
