import Foundation

@main
struct CodexUsageFileTests {
    static func main() throws {
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "") throws {
            let passed = try condition()
            precondition(passed, message)
        }
        func json(_ object: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: object)
        }

        let now = Date(timeIntervalSince1970: 1_790_985_600)
        let config = ProviderConfig(id: "codex-local", displayName: "Codex", iconName: "terminal",
                                    brandColorHex: "#10A37F", isEnabled: true, showInStatusBar: true,
                                    apiKey: "", providerType: .codexLocal, isBuiltIn: true)
        let primaryReset = now.timeIntervalSince1970 + 3600
        let secondaryReset = now.timeIntervalSince1970 + 7200
        let apiFile: [String: Any] = [
            "source": "api",
            "sampledAt": "2026-12-17T08:11:19Z",
            "fiveHour": ["usedPct": 0, "resetsAt": primaryReset],
            "weekly": ["usedPct": 54, "resetsAt": secondaryReset],
            "credits": ["balance": "0", "availableCount": 1],
            "plan": "plus",
        ]

        let usage = CodexUsageFileProvider.parseUsage(config: config, data: try json(apiFile), now: now)
        try check(usage.errorMessage == nil)
        try check(usage.codexQuota?.resolvedSource == .online)
        try check(usage.codexQuota?.observedAt == CodexUsageFileProvider.parseISODate("2026-12-17T08:11:19Z"))
        try check(usage.codexQuota?.primary?.usedPercent == 0)
        try check(usage.codexQuota?.primary?.remainingPercent == 100)
        try check(usage.codexQuota?.primary?.windowMinutes == 300)
        try check(usage.codexQuota?.secondary?.remainingPercent == 46)
        try check(usage.codexQuota?.secondary?.windowMinutes == 10080)
        try check(usage.codexQuota?.primary?.resetsAt == Date(timeIntervalSince1970: primaryReset))
        try check(usage.fetchedAt == now && usage.currency == "Percent" && usage.totalTokens == 0)
        let shanghai = TimeZone(secondsFromGMT: 8 * 3600)!
        try check(usage.codexQuota?.sourceLabel(timeZone: shanghai) == "在线（16:11）",
                  usage.codexQuota?.sourceLabel(timeZone: shanghai) ?? "nil")

        var snapshotFile = apiFile
        snapshotFile["source"] = "snapshot"
        snapshotFile["sampledAt"] = "2026-12-16T14:55:58Z"
        snapshotFile["credits"] = ["balance": NSNull(), "availableCount": NSNull()]
        snapshotFile["plan"] = NSNull()
        let snapshot = CodexUsageFileProvider.parseUsage(config: config, data: try json(snapshotFile), now: now)
        try check(snapshot.codexQuota?.resolvedSource == .local)
        try check(snapshot.codexQuota?.observedAt == CodexUsageFileProvider.parseISODate("2026-12-16T14:55:58Z"))
        try check(snapshot.errorMessage == nil)

        // A missing window stays unavailable without inventing a value.
        var partial = apiFile
        partial["weekly"] = NSNull()
        let partialUsage = CodexUsageFileProvider.parseUsage(config: config, data: try json(partial), now: now)
        try check(partialUsage.codexQuota?.primary != nil && partialUsage.codexQuota?.secondary == nil)

        var unknown = apiFile
        unknown["extra"] = "ignored"
        try check(CodexUsageFileProvider.parseUsage(config: config, data: try json(unknown), now: now).codexQuota != nil)

        var invalid = apiFile
        invalid["source"] = "online"
        try check(CodexUsageFileProvider.parseUsage(config: config, data: try json(invalid), now: now).errorMessage != nil)
        invalid = apiFile
        invalid.removeValue(forKey: "source")
        try check(CodexUsageFileProvider.parseUsage(config: config, data: try json(invalid), now: now).errorMessage != nil)
        invalid = apiFile
        invalid["sampledAt"] = "yesterday"
        try check(CodexUsageFileProvider.parseUsage(config: config, data: try json(invalid), now: now).errorMessage != nil)
        invalid = apiFile
        invalid["fiveHour"] = ["usedPct": 101, "resetsAt": primaryReset]
        invalid["weekly"] = NSNull()
        try check(CodexUsageFileProvider.parseUsage(config: config, data: try json(invalid), now: now).errorMessage != nil,
                  "Out-of-range usage cannot be swapped for an older value")
        let noWindows: [String: Any] = ["source": "api", "sampledAt": "2026-12-17T08:11:19Z",
                                        "fiveHour": NSNull(), "weekly": NSNull()]
        try check(CodexUsageFileProvider.parseUsage(config: config, data: try json(noWindows), now: now).errorMessage != nil)
        try check(CodexUsageFileProvider.parseUsage(config: config, data: Data("broken".utf8), now: now).errorMessage != nil)
        try check(CodexUsageFileProvider.parseUsage(config: config, data: Data("[]".utf8), now: now).errorMessage != nil)

        try check(CodexUsageFileProvider.usagePath(environment: [:]) == CodexUsageFileProvider.defaultPath)
        try check(CodexUsageFileProvider.usagePath(
            environment: ["TOKENTRACKER_CODEX_USAGE_PATH": "/tmp/fixture.json"]) == "/tmp/fixture.json")
        try check(CodexUsageFileProvider.usagePath(
            environment: ["TOKENTRACKER_CODEX_USAGE_PATH": "relative.json"]) == CodexUsageFileProvider.defaultPath)

        let missingPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-codex-usage-" + UUID().uuidString + ".json").path
        let missing = CodexUsageFileProvider.readUsage(config: config, path: missingPath, now: now)
        try check(missing.errorMessage?.contains(missingPath) == true && missing.codexQuota == nil)

        print("Codex usage-file checks passed: api/snapshot sources, windows, staleness labels, schema errors, path override")
    }
}
