import Foundation

@main
struct CodexOnlineTests {
    static func main() async throws {
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "") throws {
            let passed = try condition()
            precondition(passed, message)
        }
        func reason(_ outcome: CodexOnlineQuotaProvider.CodexOnlineOutcome) -> String? {
            if case .unavailable(let text) = outcome { return text }
            return nil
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
        let normal: [String: Any] = [
            "plan_type": "plus",
            "rate_limit": [
                "primary_window": ["used_percent": 0, "limit_window_seconds": 18000,
                                   "reset_at": primaryReset],
                "secondary_window": ["used_percent": 54, "limit_window_seconds": 604800,
                                     "reset_at": secondaryReset],
            ],
        ]

        let snapshot = CodexOnlineQuotaProvider.parseOnline(data: try json(normal), now: now)!
        try check(snapshot.source == .online)
        try check(snapshot.observedAt == now)
        try check(snapshot.primary?.usedPercent == 0)
        try check(snapshot.primary?.remainingPercent == 100)
        try check(snapshot.secondary?.remainingPercent == 46)
        try check(snapshot.primary?.compactLabel(fallback: "短") == "5h")
        try check(snapshot.secondary?.label(fallback: "长") == "7天")
        try check(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: primaryReset))
        let shanghai = TimeZone(secondsFromGMT: 8 * 3600)!
        try check(snapshot.sourceLabel(timeZone: shanghai) == "在线（08:00）",
                  snapshot.sourceLabel(timeZone: shanghai))
        var localSnapshot = snapshot
        localSnapshot.source = .local
        try check(localSnapshot.sourceLabel(timeZone: shanghai) == "本机快照（08:00）")
        var legacySnapshot = snapshot
        legacySnapshot.source = nil
        try check(legacySnapshot.resolvedSource == .local,
                  "Snapshots written before the source field remain local")

        var missingWindow = normal
        let normalRate = normal["rate_limit"] as! [String: Any]
        missingWindow["rate_limit"] = ["primary_window": normalRate["primary_window"]!]
        try check(CodexOnlineQuotaProvider.parseOnline(data: try json(missingWindow), now: now) == nil,
                  "A missing secondary window falls back instead of showing half a quota")
        var missingUsed = normal
        missingUsed["rate_limit"] = [
            "primary_window": ["limit_window_seconds": 18000, "reset_at": primaryReset],
            "secondary_window": ["used_percent": 54, "reset_at": secondaryReset],
        ]
        try check(CodexOnlineQuotaProvider.parseOnline(data: try json(missingUsed), now: now) == nil)
        var missingPlan = normal
        missingPlan.removeValue(forKey: "plan_type")
        try check(CodexOnlineQuotaProvider.parseOnline(data: try json(missingPlan), now: now) == nil)
        try check(CodexOnlineQuotaProvider.parseOnline(data: Data("broken".utf8), now: now) == nil)
        try check(CodexOnlineQuotaProvider.parseOnline(data: Data("[]".utf8), now: now) == nil)

        try check(reason(CodexOnlineQuotaProvider.outcome(statusCode: 401, data: Data(), now: now)) == "HTTP 401")
        try check(reason(CodexOnlineQuotaProvider.outcome(statusCode: 500, data: Data(), now: now)) == "HTTP 500")
        let success = CodexOnlineQuotaProvider.outcome(statusCode: 200, data: try json(normal), now: now)
        if case .snapshot = success {} else {
            try check(false, "A valid 200 response must produce a snapshot")
        }

        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("codex-online-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let authURL = home.appendingPathComponent("auth.json")
        let iso = ISO8601DateFormatter()
        try json(["auth_mode": "chatgpt", "last_refresh": iso.string(from: now),
                  "tokens": ["access_token": "test-token", "account_id": "acct"]])
            .write(to: authURL)
        let credentials = CodexOnlineQuotaProvider.readCredentials(home: home, now: now)
        try check(credentials?.accessToken == "test-token" && credentials?.accountID == "acct")

        try json(["auth_mode": "apikey", "tokens": ["access_token": "test-token"]]).write(to: authURL)
        try check(CodexOnlineQuotaProvider.readCredentials(home: home, now: now) == nil,
                  "API-key mode has no ChatGPT usage endpoint")
        try json(["auth_mode": "chatgpt",
                  "last_refresh": iso.string(from: now.addingTimeInterval(-9 * 24 * 3600)),
                  "tokens": ["access_token": "test-token"]]).write(to: authURL)
        try check(CodexOnlineQuotaProvider.readCredentials(home: home, now: now) == nil,
                  "Stale Codex credentials are not sent")
        try json(["auth_mode": "chatgpt", "tokens": [String: String]()]).write(to: authURL)
        try check(CodexOnlineQuotaProvider.readCredentials(home: home, now: now) == nil)
        try Data("broken".utf8).write(to: authURL)
        try check(CodexOnlineQuotaProvider.readCredentials(home: home, now: now) == nil)
        try? fm.removeItem(at: authURL)

        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        let sessionDir = home.appendingPathComponent(
            String(format: "sessions/%04d/%02d/%02d", parts.year!, parts.month!, parts.day!))
        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        var line = try json([
            "type": "event_msg",
            "timestamp": iso.string(from: now.addingTimeInterval(-60)),
            "payload": ["type": "token_count", "rate_limits": [
                "limit_id": "codex",
                "primary": ["used_percent": 25, "window_minutes": 300,
                            "resets_at": now.timeIntervalSince1970 + 1800],
                "secondary": ["used_percent": 100, "window_minutes": 10080,
                              "resets_at": now.timeIntervalSince1970 + 3600],
            ]],
        ])
        line.append(0x0A)
        try line.write(to: sessionDir.appendingPathComponent("rollout-a.jsonl"))

        let offline = await CodexOnlineQuotaProvider.queryOnline(home: home, now: now)
        try check(reason(offline) == "未找到有效的 ChatGPT 登录凭据")
        let fallback = CodexOnlineQuotaProvider.makeUsage(config: config, home: home, now: now, online: offline)
        try check(fallback.codexQuota?.resolvedSource == .local)
        try check(fallback.codexQuota?.primary?.usedPercent == 25)
        try check(fallback.codexQuota?.secondary?.remainingPercent == 0)
        try check(fallback.errorMessage == nil, "A successful local snapshot needs no error banner")

        let onlineSnapshot = CodexQuotaSnapshot(
            primary: CodexQuotaWindow(usedPercent: 10, windowMinutes: 300,
                                      resetsAt: now.addingTimeInterval(3000)),
            secondary: CodexQuotaWindow(usedPercent: 40, windowMinutes: 10080,
                                        resetsAt: now.addingTimeInterval(6000)),
            observedAt: now, source: .online)
        let onlineUsage = CodexOnlineQuotaProvider.makeUsage(
            config: config, home: home, now: now, online: .snapshot(onlineSnapshot))
        try check(onlineUsage.codexQuota?.resolvedSource == .online)
        try check(onlineUsage.codexQuota?.primary?.usedPercent == 10,
                  "Online data wins over a newer local file")
        try check(onlineUsage.fetchedAt == now && onlineUsage.errorMessage == nil)

        let emptyHome = fm.temporaryDirectory.appendingPathComponent("codex-online-empty-" + UUID().uuidString)
        defer { try? fm.removeItem(at: emptyHome) }
        try fm.createDirectory(at: emptyHome, withIntermediateDirectories: true)
        let emptyOutcome = await CodexOnlineQuotaProvider.queryOnline(home: emptyHome, now: now)
        let failed = CodexOnlineQuotaProvider.makeUsage(
            config: config, home: emptyHome, now: now, online: emptyOutcome)
        try check(failed.codexQuota == nil && failed.errorMessage?.contains("未找到有效的 ChatGPT 登录凭据") == true)

        let gate = CodexOnlineQuotaProvider.OnlineGate()
        try check(gate.recentOutcome(now: now) == nil)
        gate.record(.snapshot(snapshot), at: now)
        if let cached = gate.recentOutcome(now: now.addingTimeInterval(299)),
           case .snapshot = cached {} else {
            try check(false, "Attempts inside five minutes reuse the cached outcome")
        }
        try check(gate.recentOutcome(now: now.addingTimeInterval(300)) == nil)
        try check(CodexOnlineQuotaProvider.minimumOnlineInterval >= 300)

        print("Codex online quota checks passed: parsing, schema fallback, credentials, source labels, local fallback, five-minute gate")
    }
}
