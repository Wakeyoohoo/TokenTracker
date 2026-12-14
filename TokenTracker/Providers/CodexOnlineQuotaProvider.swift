import Foundation
import CoreFoundation

/// Online-first Codex quota provider. Reads `auth.json` without writing it and falls
/// back to the local session snapshot when the account or online request is unavailable.
struct CodexOnlineQuotaProvider: UsageProvider {
    static var providerType: ProviderType { .codexLocal }

    /// Same subscription windows Orca reads from the ChatGPT backend.
    static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    static let minimumOnlineInterval: TimeInterval = 300
    private static let maximumCredentialAge: TimeInterval = 8 * 24 * 3600

    private let gate = OnlineGate()

    func fetchUsage(config: ProviderConfig) async throws -> UsageData {
        let now = Date()
        let home = try CodexLocalProvider.codexHome()
        let outcome: CodexOnlineOutcome
        if let recent = gate.recentOutcome(now: now) {
            outcome = recent
        } else {
            outcome = await Self.queryOnline(home: home, now: now)
            gate.record(outcome, at: now)
        }
        return Self.makeUsage(config: config, home: home, now: now, online: outcome)
    }

    // MARK: - Credentials

    struct Credentials {
        let accessToken: String
        let accountID: String?
    }

    /// Returns nil unless the file describes a fresh ChatGPT login.
    static func readCredentials(home: URL, now: Date = Date()) -> Credentials? {
        let url = home.appendingPathComponent("auth.json")
        guard let data = try? Data(contentsOf: url),
              let auth = try? JSONDecoder().decode(AuthFile.self, from: data),
              auth.authMode == "chatgpt",
              let token = auth.tokens?.accessToken,
              !token.isEmpty else { return nil }
        // Codex refreshes on use, so an eight-day-old auth file is almost certainly expired.
        if let refreshed = auth.lastRefresh.flatMap(parseISODate),
           now.timeIntervalSince(refreshed) > maximumCredentialAge { return nil }
        return Credentials(accessToken: token, accountID: auth.tokens?.accountID)
    }

    // MARK: - Networking

    static func queryOnline(home: URL, now: Date) async -> CodexOnlineOutcome {
        guard let credentials = readCredentials(home: home, now: now) else {
            return .unavailable("未找到有效的 ChatGPT 登录凭据")
        }

        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("TokenTracker", forHTTPHeaderField: "User-Agent")
        request.setValue("codex-1", forHTTPHeaderField: "OpenAI-Beta")
        request.setValue("tokentracker", forHTTPHeaderField: "originator")
        if let accountID = credentials.accountID {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable("响应无效")
            }
            return outcome(statusCode: http.statusCode, data: data, now: now)
        } catch {
            return .unavailable("网络请求失败")
        }
    }

    static func outcome(statusCode: Int, data: Data, now: Date) -> CodexOnlineOutcome {
        guard statusCode == 200 else { return .unavailable("HTTP \(statusCode)") }
        guard let snapshot = parseOnline(data: data, now: now) else {
            return .unavailable("响应结构不兼容")
        }
        return .snapshot(snapshot)
    }

    /// Requires both subscription windows; a partial response is treated as a schema change.
    static func parseOnline(data: Data, now: Date) -> CodexQuotaSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let planType = root["plan_type"] as? String, !planType.isEmpty,
              let rateLimit = root["rate_limit"] as? [String: Any],
              let primary = parseWindow(rateLimit["primary_window"], fallbackMinutes: 300),
              let secondary = parseWindow(rateLimit["secondary_window"], fallbackMinutes: 10080)
        else { return nil }
        return CodexQuotaSnapshot(primary: primary, secondary: secondary,
                                  observedAt: now, source: .online)
    }

    private static func parseWindow(_ raw: Any?, fallbackMinutes: Int) -> CodexQuotaWindow? {
        guard let window = raw as? [String: Any],
              let used = number(window["used_percent"]), (0...100).contains(used),
              let reset = number(window["reset_at"]), reset > 0,
              reset <= Date.distantFuture.timeIntervalSince1970
        else { return nil }

        let minutes = number(window["limit_window_seconds"]).flatMap { seconds -> Int? in
            guard seconds > 0, seconds < 60 * 60 * 24 * 3650 else { return nil }
            return Int((seconds / 60).rounded(.up))
        } ?? fallbackMinutes
        return CodexQuotaWindow(usedPercent: used, windowMinutes: minutes,
                                resetsAt: Date(timeIntervalSince1970: reset))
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

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    // MARK: - Result assembly

    enum CodexOnlineOutcome {
        case snapshot(CodexQuotaSnapshot)
        case unavailable(String)
    }

    static func makeUsage(config: ProviderConfig, home: URL, now: Date,
                          online: CodexOnlineOutcome) -> UsageData {
        switch online {
        case .snapshot(let snapshot):
            var usage = UsageData.empty(providerId: config.id, providerName: config.displayName)
            usage.currency = "Percent"
            usage.fetchedAt = now
            usage.codexQuota = snapshot
            return usage
        case .unavailable(let reason):
            let local = (try? CodexLocalProvider.readUsage(config: config, home: home, now: now))
                ?? .error(providerId: config.id, providerName: config.displayName,
                          message: "未找到近期 Codex 额度快照。")
            guard local.codexQuota == nil else { return local }
            var failed = local
            failed.errorMessage = "在线额度不可用（\(reason)）；"
                + (local.errorMessage ?? "未找到近期 Codex 额度快照。")
            return failed
        }
    }

    /// Serializes throttled online attempts so polling never exceeds the five-minute floor.
    final class OnlineGate {
        private let lock = NSLock()
        private var lastAttempt: Date?
        private var outcome: CodexOnlineOutcome?

        func recentOutcome(now: Date) -> CodexOnlineOutcome? {
            lock.lock()
            defer { lock.unlock() }
            guard let lastAttempt,
                  now.timeIntervalSince(lastAttempt) < CodexOnlineQuotaProvider.minimumOnlineInterval
            else { return nil }
            return outcome
        }

        func record(_ outcome: CodexOnlineOutcome, at now: Date) {
            lock.lock()
            defer { lock.unlock() }
            lastAttempt = now
            self.outcome = outcome
        }
    }

    private struct AuthFile: Decodable {
        let authMode: String?
        let lastRefresh: String?
        let tokens: Tokens?

        enum CodingKeys: String, CodingKey {
            case authMode = "auth_mode", lastRefresh = "last_refresh", tokens
        }
    }

    private struct Tokens: Decodable {
        let accessToken: String?
        let accountID: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", accountID = "account_id"
        }
    }
}
