import Foundation

@main
struct GeminiUsageTests {
    static func main() async throws {
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "") throws {
            let passed = try condition()
            precondition(passed, message)
        }
        func json(_ object: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: object)
        }
        func expectNoData(_ data: Data, config: ProviderConfig, now: Date) throws {
            do {
                _ = try GeminiProvider.parseUsage(config: config, data: data, now: now)
                preconditionFailure("Invalid input must not become zero quota")
            } catch let error as ProviderError {
                try check(error.localizedDescription.contains("无数据"), error.localizedDescription)
            }
        }

        let now = Date(timeIntervalSince1970: 1_798_000_000)
        let config = ProviderConfig(id: "gemini", displayName: "Google Gemini", iconName: "diamond",
                                    brandColorHex: "#4285F4", isEnabled: true, showInStatusBar: true,
                                    apiKey: "", providerType: .gemini, isBuiltIn: true)
        let payload: [String: Any] = [
            "status": "SUCCESS",
            "response": "quota table",
            "command": ["name": "usage", "data": ["groups": [
                ["name": "Gemini Models", "buckets": [
                    ["id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.9457541108,
                     "reset_time": "2026-12-30T05:43:42Z"],
                    ["id": "gemini-5h", "window": "5h", "remaining_fraction": 0.8282883167,
                     "reset_time": "2026-12-23T15:19:52Z"]
                ]],
                ["name": "Claude and GPT models", "buckets": [
                    ["id": "3p-weekly", "window": "weekly", "remaining_fraction": 1],
                    ["id": "3p-5h", "window": "5h", "remaining_fraction": 1]
                ]]
            ]]]
        ]
        let data = try json(payload)
        let usage = try GeminiProvider.parseUsage(config: config, data: data, now: now)
        try check(usage.currency == "Percent" && usage.totalQuota == 100)
        try check(usage.remainingBalance != nil && abs(usage.remainingBalance! - 82.82883167) < 0.000001)
        try check(usage.usedAmount != nil && abs(usage.usedAmount! - 17.17116833) < 0.000001)
        try check(usage.weeklyRemainingPercent != nil && abs(usage.weeklyRemainingPercent! - 94.57541108) < 0.000001)
        try check(usage.refreshExpiryTimestamp == 1_798_039_192)
        try check(usage.weeklyRefreshExpiryTimestamp == 1_798_609_422)
        try check(usage.modelBreakdown.count == 2)
        try check(usage.modelBreakdown[1].remainingQuota == 100)
        try check(usage.modelBreakdown[1].weeklyRemainingPercent == 100)
        try check(usage.fetchedAt == now && usage.rawResponse == "quota table")

        let provider = GeminiProvider(commandRunner: { timeout in
            try check(timeout == GeminiProvider.fetchTimeout)
            return data
        })
        let fetched = try await provider.fetchUsage(config: config)
        try check(fetched.modelBreakdown.count == 2 && fetched.remainingBalance != nil)

        var zeroPayload = payload
        zeroPayload["command"] = ["data": ["groups": [[
            "name": "Gemini Models",
            "buckets": [["window": "5h", "remaining_fraction": 0],
                        ["window": "weekly", "remaining_fraction": 0]]
        ]]]]
        let zero = try GeminiProvider.parseUsage(config: config, data: try json(zeroPayload), now: now)
        try check(zero.remainingBalance == 0 && zero.weeklyRemainingPercent == 0 && zero.usedAmount == 100)

        var noReset = payload
        noReset["command"] = ["data": ["groups": [[
            "name": "Gemini Models",
            "buckets": [["window": "5h", "remaining_fraction": 0.5, "reset_time": "invalid"]]
        ]]]]
        let withoutReset = try GeminiProvider.parseUsage(config: config, data: try json(noReset), now: now)
        try check(withoutReset.remainingBalance == 50 && withoutReset.refreshExpiryTimestamp == nil)
        try check(withoutReset.weeklyRemainingPercent == nil)

        try expectNoData(Data("broken".utf8), config: config, now: now)
        try expectNoData(try json(["status": "FAILED"]), config: config, now: now)
        try expectNoData(try json(["status": "SUCCESS", "command": ["data": ["groups": []]]]),
                         config: config, now: now)
        try expectNoData(try json(["status": "SUCCESS", "command": ["data": ["groups": [[
            "name": "Gemini Models", "buckets": [["window": "5h", "remaining_fraction": 1.2]]
        ]]]]]), config: config, now: now)
        try expectNoData(try json(["status": "SUCCESS", "command": ["data": ["groups": [[
            "name": "Gemini Models", "buckets": [["window": "5h", "remaining_fraction": true]]
        ]]]]]), config: config, now: now)

        if ProcessInfo.processInfo.environment["TOKENTRACKER_GEMINI_LIVE_TEST"] == "1" {
            let live = try await GeminiProvider().fetchUsage(config: config)
            try check(live.remainingBalance != nil || live.weeklyRemainingPercent != nil)
            try check(!live.modelBreakdown.isEmpty)
            print("Live agy usage check passed: \(live.modelBreakdown.count) model groups")
        }

        print("Gemini usage checks passed: agy parsing, both model groups, zero quotas, no-data handling")
    }
}
