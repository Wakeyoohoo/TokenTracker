import Foundation

@main
struct MiniMaxQuotaTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_790_985_600)
        let config = ProviderConfig(id: "minimax", displayName: "MiniMax", iconName: "waveform",
                                    brandColorHex: "#8B5CF6", isEnabled: true, showInStatusBar: true,
                                    apiKey: "", providerType: .miniMax, isBuiltIn: true)
        func parse(_ models: [[String: Any]]) throws -> UsageData {
            let data = try JSONSerialization.data(withJSONObject: ["model_remains": models])
            return try MiniMaxProvider().parseResponse(data: data, rawString: "", config: config, now: now)
        }
        let quota = try parse([
            ["model_name": "video", "current_interval_remaining_percent": 100,
             "current_weekly_remaining_percent": 100, "weekly_remains_time": 1000],
            ["model_name": "general", "current_interval_remaining_percent": 90,
             "current_weekly_remaining_percent": 35,
             "end_time": (now.timeIntervalSince1970 + 7200) * 1000,
             "weekly_end_time": (now.timeIntervalSince1970 + 172800) * 1000]
        ])
        precondition(quota.currency == "Percent" && quota.remainingBalance == 90)
        precondition(quota.weeklyRemainingPercent == 35, "Weekly must not reuse session percent or another model")
        precondition(quota.refreshExpiryTimestamp == now.timeIntervalSince1970 + 7200)
        precondition(quota.weeklyRefreshExpiryTimestamp == now.timeIntervalSince1970 + 172800)
        precondition(quota.modelBreakdown.last?.weeklyRemainingPercent == 35)

        let weeklyOnly = try parse([["model_name": "general", "current_weekly_remaining_percent": 0,
                                    "weekly_remains_time": 0]])
        precondition(weeklyOnly.remainingBalance == nil && weeklyOnly.usagePercentage == nil)
        precondition(weeklyOnly.weeklyRemainingPercent == 0, "A real exhausted weekly quota must remain zero")
        precondition(weeklyOnly.weeklyRefreshExpiryTimestamp == now.timeIntervalSince1970)
        let sessionOnly = try parse([["current_interval_remaining_percent": 0, "remains_time": 3_600_000]])
        precondition(sessionOnly.remainingBalance == 0 && sessionOnly.usedAmount == 100)
        precondition(sessionOnly.weeklyRemainingPercent == nil && sessionOnly.weeklyRefreshExpiryTimestamp == nil)
        precondition(sessionOnly.refreshExpiryTimestamp == now.timeIntervalSince1970 + 3600)

        for invalid: Any in [NSNull(), true, "NaN", "Infinity", -1, 101] {
            let partial = try parse([["current_interval_remaining_percent": 25,
                                     "current_weekly_remaining_percent": invalid]])
            precondition(partial.remainingBalance == 25 && partial.weeklyRemainingPercent == nil)
        }
        let empty = try parse([])
        precondition(empty.remainingBalance == nil && empty.weeklyRemainingPercent == nil)

        let fallbackData = Data(#"{"data":{"total_balance":100,"available_balance":0}}"#.utf8)
        let fallback = try MiniMaxProvider().parseResponse(data: fallbackData, rawString: "", config: config, now: now)
        precondition(fallback.currency == "单位" && fallback.remainingBalance == 0)
        precondition(fallback.weeklyRemainingPercent == nil)
        var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(quota)) as! [String: Any]
        oldJSON.removeValue(forKey: "weeklyRemainingPercent")
        oldJSON["modelBreakdown"] = (oldJSON["modelBreakdown"] as! [[String: Any]]).map { model in
            var copy = model; copy.removeValue(forKey: "weeklyRemainingPercent"); return copy
        }
        let decoded = try JSONDecoder().decode(UsageData.self, from: JSONSerialization.data(withJSONObject: oldJSON))
        precondition(decoded.weeklyRemainingPercent == nil && decoded.modelBreakdown.allSatisfy { $0.weeklyRemainingPercent == nil })
        print("MiniMax quota tests passed: independent windows, same model/reset scope, missing vs zero, invalid values, legacy decode")
    }
}
