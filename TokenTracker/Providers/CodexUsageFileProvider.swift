import Foundation
import CoreFoundation

struct CodexUsageFallbackError: LocalizedError {
    let usage: UsageData

    var errorDescription: String? { CodexUsageFileProvider.fallbackMessage }

    func retainedUsage(current: UsageData?) -> UsageData? {
        var retained = usage.codexQuota != nil ? usage : current
        retained?.errorMessage = localizedDescription
        return retained
    }
}

/// Runs the unified Codex fetcher, then reads its JSON output. The script remains
/// the only component that calls Codex or scans session logs.
struct CodexUsageFileProvider: UsageProvider {
    static var providerType: ProviderType { .codexLocal }

    typealias ScriptRunner = (String, TimeInterval) async -> Bool

    static let defaultPath = "/tmp/tokentracker/codex-usage.json"
    static let fetchTimeout: TimeInterval = 10
    static let fallbackMessage = "在线取数失败，已用本机快照"
    static let fiveHourMinutes = 300
    static let weeklyMinutes = 10080

    private let scriptPath: String?
    private let scriptRunner: ScriptRunner

    init(
        scriptPath: String? = Bundle.main.path(forResource: "codex-usage", ofType: "py"),
        scriptRunner: @escaping ScriptRunner = CodexUsageFileProvider.runScript
    ) {
        self.scriptPath = scriptPath
        self.scriptRunner = scriptRunner
    }

    /// `TOKENTRACKER_CODEX_USAGE_PATH` must be absolute so tests never pick a
    /// relative path from an unexpected working directory.
    static func usagePath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        guard let override = environment["TOKENTRACKER_CODEX_USAGE_PATH"],
              override.hasPrefix("/") else { return defaultPath }
        return override
    }

    func fetchUsage(config: ProviderConfig) async throws -> UsageData {
        try await fetchUsage(config: config, path: Self.usagePath(), now: Date())
    }

    func fetchUsage(config: ProviderConfig, path: String, now: Date) async throws -> UsageData {
        var fetched = false
        if let scriptPath {
            fetched = await scriptRunner(scriptPath, Self.fetchTimeout)
        }
        var usage = await Task.detached(priority: .utility) {
            Self.readUsage(config: config, path: path, now: now)
        }.value
        guard fetched, usage.codexQuota?.resolvedSource != .local else {
            usage.errorMessage = Self.fallbackMessage
            throw CodexUsageFallbackError(usage: usage)
        }
        return usage
    }

    static func readUsage(config: ProviderConfig, path: String, now: Date) -> UsageData {
        guard let data = FileManager.default.contents(atPath: path) else {
            return .error(providerId: config.id, providerName: config.displayName,
                          message: "未找到额度文件 \(path)。运行 scripts/codex-usage.py "
                              + "或安装定时任务（见 docs/codex-usage.md）。")
        }
        return parseUsage(config: config, data: data, now: now)
    }

    static func parseUsage(config: ProviderConfig, data: Data, now: Date) -> UsageData {
        func fail(_ message: String) -> UsageData {
            .error(providerId: config.id, providerName: config.displayName, message: message)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return fail("额度文件不是合法 JSON 对象。")
        }
        guard let rawSource = root["source"] as? String,
              let source = quotaSource(from: rawSource) else {
            return fail("额度文件的 source 必须是 api 或 snapshot。")
        }
        guard let sampledText = root["sampledAt"] as? String,
              let sampledAt = parseISODate(sampledText) else {
            return fail("额度文件缺少合法的 sampledAt。")
        }
        let primary = parseWindow(root["fiveHour"], minutes: fiveHourMinutes)
        let secondary = parseWindow(root["weekly"], minutes: weeklyMinutes)
        guard primary != nil || secondary != nil else {
            return fail("额度文件没有可用的 5h/7d 数据。")
        }

        var usage = UsageData.empty(providerId: config.id, providerName: config.displayName)
        usage.currency = "Percent"
        usage.fetchedAt = now
        usage.codexQuota = CodexQuotaSnapshot(primary: primary, secondary: secondary,
                                              observedAt: sampledAt, source: source)
        return usage
    }

    /// File names `fiveHour`/`weekly` fix the window width; the script omits it.
    private static func parseWindow(_ raw: Any?, minutes: Int) -> CodexQuotaWindow? {
        guard let window = raw as? [String: Any],
              let used = number(window["usedPct"]), (0...100).contains(used) else { return nil }
        let reset = number(window["resetsAt"]).flatMap { value -> Date? in
            value > 0 && value <= Date.distantFuture.timeIntervalSince1970
                ? Date(timeIntervalSince1970: value) : nil
        }
        return CodexQuotaWindow(usedPercent: used, windowMinutes: minutes, resetsAt: reset)
    }

    private static func quotaSource(from raw: String) -> CodexQuotaSource? {
        switch raw {
        case "api": return .online
        case "snapshot": return .local
        default: return nil
        }
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    static func parseISODate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private static func runScript(at path: String, timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let timeoutItem = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            process.terminationHandler = { process in
                timeoutItem.cancel()
                continuation.resume(returning: process.terminationStatus == 0)
            }
            do {
                try process.run()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
            } catch {
                timeoutItem.cancel()
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }
}
