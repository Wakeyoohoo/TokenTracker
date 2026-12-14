import Foundation

@main
struct CodexLocalTests {
    static func main() throws {
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "") throws {
            let passed = try condition()
            precondition(passed, message)
        }
        let now = Date(timeIntervalSince1970: 1_790_985_600)
        let config = ProviderConfig(id: "codex-local", displayName: "Codex", iconName: "terminal",
                                    brandColorHex: "#10A37F", isEnabled: true, showInStatusBar: true,
                                    apiKey: "", providerType: .codexLocal, isBuiltIn: true)
        func event(age: Double = 0, limits: [String: Any], type: String = "event_msg") throws -> Data {
            let date = ISO8601DateFormatter().string(from: now.addingTimeInterval(-age))
            return try JSONSerialization.data(withJSONObject: ["type": type, "timestamp": date,
                "payload": ["type": "token_count", "rate_limits": limits]])
        }
        let windows: [String: Any] = ["limit_id": "codex",
            "primary": ["used_percent": 0, "window_minutes": 300, "resets_at": now.timeIntervalSince1970 + 3600],
            "secondary": ["used_percent": 100, "window_minutes": 10080, "resets_at": now.timeIntervalSince1970 + 7200]]
        let data = try event(limits: windows)
        let snapshot = CodexLocalProvider.parseEvent(data, now: now)!
        try check(snapshot.primary?.remainingPercent == 100, "Zero usage is a real value")
        try check(snapshot.secondary?.remainingPercent == 0, "Exhausted quota must stay zero")
        try check(snapshot.primary?.compactLabel(fallback: "短") == "5h")
        try check(snapshot.secondary?.label(fallback: "长") == "7天")
        try check(!snapshot.isStale(at: now))
        try check(snapshot.isStale(at: now.addingTimeInterval(901)))
        var reset = snapshot; reset.primary?.resetsAt = now
        try check(reset.isStale(at: now), "A passed reset cannot imply a full allowance")
        try check(CodexLocalProvider.parseEvent(try event(age: -120, limits: windows), now: now) == nil)
        try check(CodexLocalProvider.parseEvent(try event(limits: windows, type: "response_item"), now: now) == nil)
        try check(CodexLocalProvider.parseEvent(Data("broken".utf8), now: now) == nil)
        var foreign = windows; foreign["limit_id"] = "codex-review"
        try check(CodexLocalProvider.parseEvent(try event(limits: foreign), now: now) == nil)
        var missing = windows; missing["primary"] = NSNull()
        let partial = CodexLocalProvider.parseEvent(try event(limits: missing), now: now)!
        try check(partial.primary == nil && partial.secondary?.usedPercent == 100)
        var invalid = windows; invalid["primary"] = ["used_percent": -1]
        try check(CodexLocalProvider.parseEvent(try event(limits: invalid), now: now)?.primary == nil)
        invalid["primary"] = ["used_percent": 101]
        try check(CodexLocalProvider.parseEvent(try event(limits: invalid), now: now)?.primary == nil)
        invalid["primary"] = ["used_percent": "unknown"]
        let invalidWindow = CodexLocalProvider.parseEvent(try event(limits: invalid), now: now)!
        try check(invalidWindow.primary == nil && invalidWindow.secondary?.usedPercent == 100)
        invalid["primary"] = ["used_percent": 25, "window_minutes": "unknown", "resets_at": 1e100]
        let invalidMetadata = CodexLocalProvider.parseEvent(try event(limits: invalid), now: now)!.primary!
        try check(invalidMetadata.usedPercent == 25 && invalidMetadata.windowMinutes == nil && invalidMetadata.resetsAt == nil)
        var legacy = windows; legacy.removeValue(forKey: "limit_id")
        try check(CodexLocalProvider.parseEvent(try event(limits: legacy), now: now)?.primary != nil)
        let unknownDuration = CodexLocalProvider.parseEvent(try event(limits: ["primary": ["used_percent": 25]]), now: now)!
        try check(unknownDuration.primary?.label(fallback: "短周期") == "短周期")

        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("codex-local-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        let directory = home.appendingPathComponent(String(format: "sessions/%04d/%02d/%02d", parts.year!, parts.month!, parts.day!))
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try check(try CodexLocalProvider.readUsage(config: config, home: home, now: now).errorMessage != nil)
        let a = directory.appendingPathComponent("rollout-a.jsonl")
        let b = directory.appendingPathComponent("rollout-b.jsonl")
        var first = try event(age: 120, limits: windows); first.append(0x0A)
        try first.write(to: a)
        var second = try event(age: 60, limits: missing); second.append(0x0A)
        // An incomplete newer record is not yet an observation.
        second.append(try event(limits: windows))
        try second.write(to: b)
        // mtime does not decide which snapshot wins.
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(300)], ofItemAtPath: a.path)
        let usage = try CodexLocalProvider.readUsage(config: config, home: home, now: now)
        try check(usage.codexQuota?.observedAt == now.addingTimeInterval(-60))
        try check(usage.codexQuota?.primary == nil, "Do not merge an older primary into a newer partial snapshot")
        try check(usage.codexQuota?.secondary?.usedPercent == 100)
        try check(usage.rawResponse == nil && usage.totalTokens == 0 && usage.remainingBalance == nil)
        let empty = try event(limits: ["limit_id": "codex", "primary": NSNull(), "secondary": NSNull()])
        var emptyLine = empty; emptyLine.append(0x0A)
        try emptyLine.write(to: b)
        try check(try CodexLocalProvider.readUsage(config: config, home: home, now: now).errorMessage != nil,
                     "The newest unavailable snapshot must not resurrect an older available one")
        // Large transcripts are tail-read; a chopped first line is safely skipped.
        var large = Data(repeating: 0x78, count: 300_000); large.append(0x0A); large.append(data); large.append(0x0A)
        try large.write(to: a); try fm.removeItem(at: b)
        try check(try CodexLocalProvider.readUsage(config: config, home: home, now: now).codexQuota?.primary?.usedPercent == 0)
        let outside = home.appendingPathComponent("outside.jsonl")
        try emptyLine.write(to: outside)
        try fm.createSymbolicLink(at: b, withDestinationURL: outside)
        try check(try CodexLocalProvider.readUsage(config: config, home: home, now: now).codexQuota?.primary != nil,
                     "Ignore session-file symlinks")
        // Existing provider caches decode without the new optional field.
        var encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(usage)) as! [String: Any]
        encoded.removeValue(forKey: "codexQuota")
        let oldData = try JSONSerialization.data(withJSONObject: encoded)
        try check(try JSONDecoder().decode(UsageData.self, from: oldData).codexQuota == nil)
        print("Codex local quota checks passed: parser, stale/reset, pool isolation, bounded tails, partial writes, symlinks, compatibility")
    }
}
