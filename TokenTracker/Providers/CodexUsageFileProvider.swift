import Foundation
import CoreFoundation

/// Reads the unified quota file written by `scripts/codex-usage.py`.
/// The script is the only fetcher and fallback owner; this provider never calls
/// Codex, reads auth, or scans session logs.
struct CodexUsageFileProvider: UsageProvider {
    static var providerType: ProviderType { .codexLocal }

    static let defaultPath = "/tmp/tokentracker/codex-usage.json"
    static let fiveHourMinutes = 300
    static let weeklyMinutes = 10080

    /// `TOKENTRACKER_CODEX_USAGE_PATH` must be absolute so tests never pick a
    /// relative path from an unexpected working directory.
    static func usagePath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        guard let override = environment["TOKENTRACKER_CODEX_USAGE_PATH"],
              override.hasPrefix("/") else { return defaultPath }
        return override
    }

    func fetchUsage(config: ProviderConfig) async throws -> UsageData {
        let path = Self.usagePath()
        return await Task.detached(priority: .utility) {
            Self.readUsage(config: config, path: path, now: Date())
        }.value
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
}
