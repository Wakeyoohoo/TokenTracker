import Foundation
import CoreFoundation

/// Reads antigravity subscription quotas through the locally authenticated agy CLI.
struct GeminiProvider: UsageProvider {
    static var providerType: ProviderType { .gemini }
    static let fetchTimeout: TimeInterval = 30

    typealias CommandRunner = (TimeInterval) async throws -> Data
    private let commandRunner: CommandRunner

    init(commandRunner: @escaping CommandRunner = GeminiProvider.runAgyUsage) {
        self.commandRunner = commandRunner
    }

    func fetchUsage(config: ProviderConfig) async throws -> UsageData {
        if config.endpointConfig != nil {
            return try await CustomProvider().fetchUsage(config: config)
        }
        let data = try await commandRunner(Self.fetchTimeout)
        return try Self.parseUsage(config: config, data: data, now: Date())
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

    private static func runAgyUsage(timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            let stdout = Pipe()
            let stderr = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["agy", "usage", "--output-format", "json"]
            process.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr

            var environment = ProcessInfo.processInfo.environment
            let existingPath = environment["PATH"]?.split(separator: ":").map(String.init) ?? []
            environment["PATH"] = (existingPath + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])
                .reduce(into: [String]()) { result, path in
                    if !result.contains(path) { result.append(path) }
                }.joined(separator: ":")
            environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
            process.environment = environment

            let timeoutItem = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            process.terminationHandler = { process in
                timeoutItem.cancel()
                let output = stdout.fileHandleForReading.readDataToEndOfFile()
                let errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
                if process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGTERM {
                    continuation.resume(throwing: noData("agy 取数超时"))
                } else if process.terminationStatus != 0 {
                    let detail = String(data: errorOutput, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: noData(detail?.isEmpty == false
                        ? detail! : "agy usage 失败，请确认已登录并升级 agy"))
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
                continuation.resume(throwing: noData("无法启动 agy，请确认已安装"))
            }
        }
    }
}
