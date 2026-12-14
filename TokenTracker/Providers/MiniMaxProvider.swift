import Foundation
import CoreFoundation

/// MiniMax usage provider - queries balance/remaining
struct MiniMaxProvider: UsageProvider {
    static var providerType: ProviderType { .miniMax }
    
    func fetchUsage(config: ProviderConfig) async throws -> UsageData {
        guard !config.apiKey.isEmpty else {
            throw ProviderError.invalidAPIKey
        }
        
        // Try the coding plan endpoint first
        let url = URL(string: "https://www.minimaxi.com/v1/token_plan/remains")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let (data, response) = try await URLSession.shared.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ProviderError.networkError("Invalid response")
        }
        
        guard httpResponse.statusCode == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw ProviderError.httpError(httpResponse.statusCode, body)
        }
        
        let rawString = String(data: data, encoding: .utf8) ?? ""
        return try parseResponse(data: data, rawString: rawString, config: config)
    }
    
    func parseResponse(data: Data, rawString: String, config: ProviderConfig, now: Date = Date()) throws -> UsageData {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.parseError("Invalid JSON")
        }

        if let status = extractDouble(from: json, keyPath: "base_resp.status_code"), status != 0 {
            throw ProviderError.parseError("MiniMax 未返回有效额度（状态码 \(String(format: "%.0f", status))）")
        }
        let nowTimestamp = now.timeIntervalSince1970
        if let modelRemains = json["model_remains"] as? [[String: Any]] {
            let breakdowns = modelRemains.map { model in
                let remaining = remainingPercent(model["current_interval_remaining_percent"])
                let weekly = remainingPercent(model["current_weekly_remaining_percent"])
                return ModelUsage(
                    modelName: model["model_name"] as? String ?? "Unknown",
                    inputTokens: 0, outputTokens: 0, cost: remaining.map { 100 - $0 } ?? 0,
                    totalQuota: 100, remainingQuota: remaining,
                    refreshExpiryTimestamp: resetTimestamp(model, end: "end_time", duration: "remains_time", now: nowTimestamp),
                    weeklyRefreshExpiryTimestamp: resetTimestamp(model, end: "weekly_end_time", duration: "weekly_remains_time", now: nowTimestamp),
                    weeklyRemainingPercent: weekly)
            }
            // Keep both windows and their reset times tied to the same model group.
            let representative = breakdowns.first { $0.modelName.lowercased() == "general" } ?? breakdowns.first
            let remaining = representative?.remainingQuota
            return UsageData(
                providerId: config.id, providerName: config.displayName,
                inputTokens: 0, outputTokens: 0, cost: remaining.map { 100 - $0 } ?? 0,
                currency: "Percent", totalQuota: remaining == nil ? nil : 100,
                usedAmount: remaining.map { 100 - $0 }, remainingBalance: remaining,
                refreshExpiryTimestamp: representative?.refreshExpiryTimestamp,
                weeklyRefreshExpiryTimestamp: representative?.weeklyRefreshExpiryTimestamp,
                weeklyRemainingPercent: representative?.weeklyRemainingPercent,
                modelBreakdown: breakdowns, fetchedAt: now, errorMessage: nil, rawResponse: rawString)
        }

        // Preserve the existing balance-response fallback, without assigning time windows.
        let total = extractDouble(from: json, keyPath: "data.total_balance")
            ?? extractDouble(from: json, keyPath: "total_balance") ?? 0
        let remaining = extractDouble(from: json, keyPath: "data.available_balance")
            ?? extractDouble(from: json, keyPath: "available_balance")
            ?? extractDouble(from: json, keyPath: "data.remaining") ?? total
        let used = total - remaining
        return UsageData(
            providerId: config.id, providerName: config.displayName,
            inputTokens: 0, outputTokens: 0, cost: used, currency: "单位",
            totalQuota: total > 0 ? total : nil, usedAmount: used > 0 ? used : nil,
            remainingBalance: remaining, modelBreakdown: [], fetchedAt: now,
            errorMessage: nil, rawResponse: rawString)
    }

    private func remainingPercent(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        guard let number, number.isFinite, (0...100).contains(number) else { return nil }
        return number
    }

    private func resetTimestamp(_ model: [String: Any], end: String, duration: String, now: TimeInterval) -> TimeInterval? {
        // MiniMax reports Unix timestamps and countdowns in milliseconds.
        if let milliseconds = extractDouble(from: model, keyPath: end), milliseconds.isFinite, milliseconds > 0,
           milliseconds / 1000 < 253_402_300_800 {
            return milliseconds / 1000
        }
        if let milliseconds = extractDouble(from: model, keyPath: duration), milliseconds.isFinite, milliseconds >= 0,
           milliseconds / 1000 < 253_402_300_800 - now {
            return now + milliseconds / 1000
        }
        return nil
    }

    /// Extract a Double from nested JSON using dot-separated key path
    private func extractDouble(from json: [String: Any], keyPath: String) -> Double? {
        let keys = keyPath.split(separator: ".").map(String.init)
        var current: Any = json
        
        for key in keys {
            if let dict = current as? [String: Any] {
                guard let next = dict[key] else { return nil }
                current = next
            } else {
                return nil
            }
        }
        
        if let d = current as? Double { return d }
        if let i = current as? Int { return Double(i) }
        if let s = current as? String { return Double(s) }
        return nil
    }

}
