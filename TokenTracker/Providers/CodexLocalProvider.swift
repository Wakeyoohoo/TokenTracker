import Foundation

/// Passive reader. No URLSession, subprocesses, credentials, or writes to CODEX_HOME.
struct CodexLocalProvider: UsageProvider {
    static var providerType: ProviderType { .codexLocal }

    func fetchUsage(config: ProviderConfig) async throws -> UsageData {
        let home = try Self.codexHome()
        return try await Task.detached(priority: .utility) {
            try Self.readUsage(config: config, home: home, now: Date())
        }.value
    }

    static func codexHome() throws -> URL {
        let configuredHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
        guard configuredHome == nil || configuredHome!.hasPrefix("/") else {
            throw ProviderError.unsupported("CODEX_HOME 必须是绝对路径。")
        }
        return configuredHome.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    static func readUsage(config: ProviderConfig, home: URL, now: Date) throws -> UsageData {
        let root = home.appendingPathComponent("sessions").resolvingSymlinksInPath()
        let fm = FileManager.default
        var calendar = Calendar(identifier: .gregorian)
        // Codex session directories use the host's local calendar.
        calendar.timeZone = .current
        var candidates: [(url: URL, modified: Date)] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]

        // Known date directories only. No recursive home scan or archive/history crawl.
        // Include the next date for installations whose logs use UTC ahead of local time.
        for offset in -1..<14 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let path = String(format: "%04d/%02d/%02d", parts.year!, parts.month!, parts.day!)
            let directory = root.appendingPathComponent(path)
            guard directory.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { continue }
            guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { continue }
            for url in files.filter({ $0.pathExtension == "jsonl" }).sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).prefix(256) {
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                candidates.append((url, values.contentModificationDate ?? .distantPast))
            }
        }

        var newest: CodexQuotaSnapshot?
        // At most 32 file tails, 256 KiB each (8 MiB/refresh), independent of log size.
        for file in candidates.sorted(by: { $0.modified > $1.modified }).prefix(32) {
            guard let handle = try? FileHandle(forReadingFrom: file.url) else { continue }
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            let offset = size > 262_144 ? size - 262_144 : 0
            try handle.seek(toOffset: offset)
            guard let bytes = try handle.read(upToCount: 262_144) else { continue }
            var lines = bytes.split(separator: 0x0A, omittingEmptySubsequences: false)
            // A tail's first line may be partial; the final line may still be being written.
            if offset > 0, !lines.isEmpty { lines.removeFirst() }
            if bytes.last != 0x0A, !lines.isEmpty { lines.removeLast() }
            for line in lines {
                guard line.range(of: Data("\"rate_limits\"".utf8)) != nil else { continue }
                guard let snapshot = parseEvent(Data(line), now: now) else { continue }
                if newest == nil || snapshot.observedAt > newest!.observedAt { newest = snapshot }
            }
        }

        guard let snapshot = newest else {
            return .error(providerId: config.id, providerName: config.displayName,
                          message: "未找到近期 Codex 额度快照。正常使用 Codex 后再刷新；本地读取不会主动查询账号。")
        }
        var usage = UsageData.empty(providerId: config.id, providerName: config.displayName)
        usage.currency = "Percent"
        usage.fetchedAt = now
        usage.codexQuota = snapshot
        if snapshot.primary == nil && snapshot.secondary == nil {
            usage.errorMessage = "最新快照未提供可用额度，不能推算剩余。"
        }
        // Never copy raw transcript content, account identity, credits, or tokens into the UI.
        return usage
    }

    static func parseEvent(_ data: Data, now: Date) -> CodexQuotaSnapshot? {
        guard let event = try? JSONDecoder().decode(Event.self, from: data),
              event.type == "event_msg", event.payload.type == "token_count",
              let limits = event.payload.rateLimits,
              limits.limitID == nil || limits.limitID == "codex",
              let timestamp = parseDate(event.timestamp), timestamp <= now.addingTimeInterval(60) else { return nil }
        return CodexQuotaSnapshot(primary: limits.primary?.window, secondary: limits.secondary?.window,
                                  observedAt: timestamp, source: .local)
    }

    private static func parseDate(_ value: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: value) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: value)
    }

    private struct Event: Decodable {
        let timestamp: String
        let type: String
        let payload: Payload
    }
    private struct Payload: Decodable {
        let type: String
        let rateLimits: Limits?
        enum CodingKeys: String, CodingKey { case type; case rateLimits = "rate_limits" }
    }
    private struct Limits: Decodable {
        let limitID: String?
        let primary: Window?
        let secondary: Window?
        enum CodingKeys: String, CodingKey { case primary, secondary; case limitID = "limit_id" }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            limitID = try values.decodeIfPresent(String.self, forKey: .limitID)
            // Invalid/missing windows stay unavailable without reviving an older snapshot.
            primary = try? values.decode(Window.self, forKey: .primary)
            secondary = try? values.decode(Window.self, forKey: .secondary)
        }
    }
    private struct Window: Decodable {
        let usedPercent: Double?
        let windowMinutes: Int?
        let resetsAt: Double?
        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent", windowMinutes = "window_minutes", resetsAt = "resets_at"
        }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            usedPercent = try? values.decode(Double.self, forKey: .usedPercent)
            windowMinutes = try? values.decode(Int.self, forKey: .windowMinutes)
            resetsAt = try? values.decode(Double.self, forKey: .resetsAt)
        }
        var window: CodexQuotaWindow? {
            guard let used = usedPercent, used.isFinite, (0...100).contains(used) else { return nil }
            let reset = resetsAt.flatMap {
                $0.isFinite && $0 > 0 && $0 <= Date.distantFuture.timeIntervalSince1970
                    ? Date(timeIntervalSince1970: $0) : nil
            }
            return CodexQuotaWindow(usedPercent: used,
                                    windowMinutes: windowMinutes.flatMap { $0 > 0 ? $0 : nil }, resetsAt: reset)
        }
    }
}
