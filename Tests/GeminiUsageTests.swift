import Foundation

@main
struct GeminiUsageTests {
    static func main() async throws {
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "",
                   line: Int = #line) throws {
            let passed = try condition()
            if !passed {
                FileHandle.standardError.write(Data("FAILED at line \(line): \(message)\n".utf8))
            }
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
        let agyData = try json(payload)
        let usage = try GeminiProvider.parseUsage(config: config, data: agyData, now: now)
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
        try check(usage.geminiAccounts == nil)

        // Orca unavailable: the direct single-account agy reading stands.
        let fallbackProvider = GeminiProvider(orcaRunner: { timeout in
            try check(timeout == GeminiProvider.orcaTimeout)
            throw ProviderError.unsupported("无数据：orca unavailable")
        }, agyRunner: { timeout in
            try check(timeout == GeminiProvider.fetchTimeout)
            return agyData
        })
        let fetched = try await fallbackProvider.fetchUsage(config: config)
        try check(fetched.modelBreakdown.count == 2 && fetched.remainingBalance != nil)
        try check(fetched.geminiAccounts == nil)

        func bucket(_ id: String, group: String, windowMinutes: Int, usedPercent: Double, resetsAt: Double?) -> [String: Any] {
            ["id": id, "group": group, "windowMinutes": windowMinutes,
             "usedPercent": usedPercent, "resetsAt": resetsAt ?? NSNull()]
        }
        let orcaPayload: [String: Any] = [
            "id": "test",
            "ok": true,
            "result": ["rateLimits": [
                "antigravityAccounts": [
                    [
                        "accountId": "acc-active",
                        "email": "active@example.com",
                        "active": true,
                        "selected": true,
                        "rateLimits": [
                            "provider": "antigravity",
                            "status": "ok",
                            "error": NSNull(),
                            "updatedAt": 1_798_594_541_249,
                            "buckets": [
                                bucket("gemini-weekly", group: "Gemini Models", windowMinutes: 10080,
                                       usedPercent: 50, resetsAt: 1_799_199_153_000),
                                bucket("gemini-5h", group: "Gemini Models", windowMinutes: 300,
                                       usedPercent: 30, resetsAt: 1_798_612_353_000),
                                bucket("3p-weekly", group: "Claude and GPT models", windowMinutes: 10080,
                                       usedPercent: 0, resetsAt: 1_798_643_782_000),
                                bucket("3p-5h", group: "Claude and GPT models", windowMinutes: 300,
                                       usedPercent: 50, resetsAt: nil)
                            ]
                        ]
                    ],
                    [
                        "accountId": "acc-inactive",
                        "email": "inactive@example.com",
                        "active": false,
                        "rateLimits": [
                            "status": "ok",
                            "updatedAt": 1_798_593_399_635,
                            "session": ["usedPercent": 0, "windowMinutes": 300,
                                        "resetsAt": 1_798_611_398_000],
                            "weekly": ["usedPercent": 42, "windowMinutes": 10080,
                                       "resetsAt": 1_798_609_422_000],
                            "buckets": [
                                bucket("gemini-weekly", group: "Gemini Models", windowMinutes: 10080,
                                       usedPercent: 42, resetsAt: 1_798_609_422_000),
                                bucket("gemini-5h", group: "Gemini Models", windowMinutes: 300,
                                       usedPercent: 0, resetsAt: 1_798_611_398_000),
                                bucket("3p-weekly", group: "Claude and GPT models", windowMinutes: 10080,
                                       usedPercent: 50, resetsAt: 1_798_643_782_000),
                                bucket("3p-5h", group: "Claude and GPT models", windowMinutes: 300,
                                       usedPercent: 0, resetsAt: nil)
                            ]
                        ]
                    ]
                ],
                "inactiveAntigravityReads": [
                    ["accountId": "acc-inactive", "status": "not-read"]
                ]
            ]]
        ]
        let orcaData = try json(orcaPayload)
        guard let orcaUsage = GeminiProvider.parseOrcaUsage(config: config, data: orcaData, now: now) else {
            preconditionFailure("Two-account orca fixture must parse")
        }
        guard let accounts = orcaUsage.geminiAccounts else {
            preconditionFailure("Orca usage must carry per-account sections")
        }
        try check(accounts.count == 2)
        let active = accounts[0]
        try check(active.accountId == "acc-active" && active.displayName == "active@example.com")
        try check(active.isActive && active.isSelected && active.isCurrent && !active.isNotRead)
        try check(active.resolvedSource == .orca)
        try check(active.fiveHourRemainingPercent == 70 && active.weeklyRemainingPercent == 50)
        try check(active.fiveHourReset == 1_798_612_353 && active.weeklyReset == 1_799_199_153)
        try check(active.groups.count == 2)
        try check(active.groups.map(\.modelName) == ["Gemini Models", "Claude and GPT models"])
        try check(active.groups[0].remainingQuota == 70 && active.groups[0].weeklyRemainingPercent == 50)
        try check(active.groups[0].refreshExpiryTimestamp == 1_798_612_353)
        try check(active.groups[0].weeklyRefreshExpiryTimestamp == 1_799_199_153)
        try check(active.groups[1].remainingQuota == 50 && active.groups[1].weeklyRemainingPercent == 100)
        try check(active.groups[1].refreshExpiryTimestamp == nil && active.groups[1].weeklyRefreshExpiryTimestamp == 1_798_643_782)
        let inactive = accounts[1]
        try check(inactive.accountId == "acc-inactive" && inactive.displayName == "inactive@example.com")
        // It is listed as not-read but antigravityAccounts has status ok rates; those win.
        try check(!inactive.isActive && !inactive.isSelected && !inactive.isCurrent && !inactive.isNotRead)
        try check(inactive.fiveHourRemainingPercent == 100 && inactive.weeklyRemainingPercent == 58)
        try check(inactive.fiveHourReset == 1_798_611_398 && inactive.weeklyReset == 1_798_609_422)
        try check(inactive.groups.count == 2)
        try check(inactive.groups.map(\.modelName) == ["Gemini Models", "Claude and GPT models"])
        try check(inactive.groups[0].weeklyRemainingPercent == 58)
        try check(inactive.groups[1].remainingQuota == 100 && inactive.groups[1].weeklyRemainingPercent == 50)
        try check(inactive.updatedAt != nil
                 && abs(inactive.updatedAt!.timeIntervalSince1970 - 1_798_593_399.635) < 0.000001)
        let cache = inactive.cacheLabel(timeZone: TimeZone(secondsFromGMT: 0)!)
        try check(cache == "缓存读数 · 最后读取 01:16")
        try check(orcaUsage.currency == "Percent" && orcaUsage.totalQuota == 100)
        try check(orcaUsage.remainingBalance == 70 && orcaUsage.usedAmount == 30)
        try check(orcaUsage.weeklyRemainingPercent == 50)
        try check(orcaUsage.refreshExpiryTimestamp == 1_798_612_353 && orcaUsage.weeklyRefreshExpiryTimestamp == 1_799_199_153)
        try check(orcaUsage.modelBreakdown.isEmpty && orcaUsage.fetchedAt == now)
        try check(orcaUsage.geminiPrimaryAccount?.accountId == "acc-active")
        try check(usage.geminiPrimaryAccount == nil)
        try check(orcaUsage.geminiAccountColumns() == [StatusBarColumn(top: "5h 100%", bottom: "7d 58%")])
        try check(usage.geminiAccountColumns().isEmpty)
        for column in orcaUsage.geminiAccountColumns() {
            try check(column.top.range(of: "^[a-zA-Z] ", options: .regularExpression) == nil)
            try check(column.bottom.range(of: "^[a-zA-Z] ", options: .regularExpression) == nil)
        }

        func menuAccount(_ id: String, _ email: String, active: Bool, notRead: Bool = false,
                         weekly: Double?) -> GeminiAccountUsage {
            GeminiAccountUsage(
                accountId: id, email: email, isActive: active, isSelected: false,
                isNotRead: notRead, updatedAt: now,
                groups: notRead ? [] : [ModelUsage(
                    modelName: "Gemini Models", inputTokens: 0, outputTokens: 0, cost: 0,
                    totalQuota: 100, remainingQuota: 90, weeklyRemainingPercent: weekly
                )]
            )
        }
        var singleAccount = UsageData.empty(providerId: config.id, providerName: config.displayName)
        singleAccount.geminiAccounts = [menuAccount("a", "a@example.com", active: true, weekly: 90)]
        try check(singleAccount.geminiAccountColumns().isEmpty)

        var threeAccounts = UsageData.empty(providerId: config.id, providerName: config.displayName)
        threeAccounts.geminiAccounts = [
            menuAccount("a", "a@example.com", active: true, weekly: 90),
            menuAccount("b", "b@example.com", active: false, weekly: 58),
            menuAccount("c", "c@example.com", active: false, weekly: 30)
        ]
        // Default cap is 1 extra column (active + first other = 2 columns total).
        try check(threeAccounts.geminiAccountColumns() == [
            StatusBarColumn(top: "5h 90%", bottom: "7d 58%")
        ])
        var missedRead = UsageData.empty(providerId: config.id, providerName: config.displayName)
        missedRead.geminiAccounts = [
            menuAccount("a", "a@example.com", active: true, weekly: 90),
            menuAccount("z", "inactive@example.com", active: false, notRead: true, weekly: nil)
        ]
        try check(missedRead.geminiAccountColumns() == [StatusBarColumn(top: "5h —", bottom: "7d —")])
        var activeMissing = UsageData.empty(providerId: config.id, providerName: config.displayName)
        activeMissing.geminiAccounts = [
            menuAccount("a", "a@example.com", active: true, notRead: true, weekly: nil),
            menuAccount("b", "b@example.com", active: false, weekly: 58)
        ]
        try check(activeMissing.geminiPrimaryAccount?.accountId == "a")
        try check(activeMissing.geminiAccountColumns() == [StatusBarColumn(top: "5h 90%", bottom: "7d 58%")])

        // Direct agy wins: the active Orca account is replaced by the fresh reading, others stay Orca cache.
        let mergedProvider = GeminiProvider(orcaRunner: { timeout in
            try check(timeout == GeminiProvider.orcaTimeout)
            return orcaData
        }, agyRunner: { timeout in
            try check(timeout == GeminiProvider.fetchTimeout)
            return agyData
        })
        let merged = try await mergedProvider.fetchUsage(config: config)
        guard let mergedAccounts = merged.geminiAccounts else {
            preconditionFailure("Direct read plus Orca roster must keep per-account sections")
        }
        try check(mergedAccounts.count == 2)
        let mergedActive = mergedAccounts[0]
        try check(mergedActive.accountId == "acc-active" && mergedActive.resolvedSource == .agy)
        try check(mergedActive.isActive && mergedActive.isSelected && !mergedActive.isNotRead)
        try check(mergedActive.updatedAt != nil && abs(mergedActive.updatedAt!.timeIntervalSinceNow) < 5)
        try check(mergedActive.fiveHourRemainingPercent != nil
                 && abs(mergedActive.fiveHourRemainingPercent! - 82.82883167) < 0.000001)
        try check(mergedActive.weeklyRemainingPercent != nil
                 && abs(mergedActive.weeklyRemainingPercent! - 94.57541108) < 0.000001)
        try check(mergedActive.groups.count == 2)
        try check(mergedActive.cacheLabel()?.hasPrefix("直读 agy · 最后读取 ") == true)
        let mergedInactive = mergedAccounts[1]
        try check(mergedInactive.accountId == "acc-inactive" && mergedInactive.resolvedSource == .orca)
        try check(mergedInactive.updatedAt != nil
                 && abs(mergedInactive.updatedAt!.timeIntervalSince1970 - 1_798_593_399.635) < 0.000001)
        try check(mergedInactive.cacheLabel(timeZone: TimeZone(secondsFromGMT: 0)!) == "缓存读数 · 最后读取 01:16")
        try check(mergedInactive.fiveHourRemainingPercent == 100 && mergedInactive.weeklyRemainingPercent == 58)
        try check(abs(merged.fetchedAt.timeIntervalSinceNow) < 5 && merged.modelBreakdown.isEmpty)
        try check(merged.remainingBalance != nil && abs(merged.remainingBalance! - 82.82883167) < 0.000001)
        try check(merged.usedAmount != nil && abs(merged.usedAmount! - 17.17116833) < 0.000001)
        try check(merged.weeklyRemainingPercent != nil && abs(merged.weeklyRemainingPercent! - 94.57541108) < 0.000001)
        try check(merged.refreshExpiryTimestamp == 1_798_039_192
                 && merged.weeklyRefreshExpiryTimestamp == 1_798_609_422)
        try check(merged.geminiPrimaryAccount?.accountId == "acc-active")
        try check(merged.geminiAccountColumns() == [StatusBarColumn(top: "5h 100%", bottom: "7d 58%")])

        // Fixed clock: updatedAt is the direct read time, not Orca's cached timestamp.
        let fixedDirect = try GeminiProvider.parseUsage(config: config, data: agyData, now: now)
        guard let fixedMerged = GeminiProvider.mergeDirectUsage(config: config, direct: fixedDirect,
                                                                orcaData: orcaData, now: now),
              let fixedActive = fixedMerged.geminiAccounts?.first else {
            preconditionFailure("mergeDirectUsage must replace the active account")
        }
        try check(fixedActive.updatedAt == now && fixedActive.resolvedSource == .agy)
        try check(fixedActive.cacheLabel(timeZone: TimeZone(secondsFromGMT: 0)!) == "直读 agy · 最后读取 04:26")
        try check(fixedMerged.fetchedAt == now)

        // Direct agy failure falls back to Orca and marks every account as Orca cache.
        let orcaFallbackProvider = GeminiProvider(orcaRunner: { timeout in
            try check(timeout == GeminiProvider.orcaTimeout)
            return orcaData
        }, agyRunner: { timeout in
            try check(timeout == GeminiProvider.fetchTimeout)
            throw ProviderError.unsupported("无数据：agy unavailable")
        })
        let orcaFallback = try await orcaFallbackProvider.fetchUsage(config: config)
        guard let fallbackAccounts = orcaFallback.geminiAccounts else {
            preconditionFailure("Orca fallback must keep per-account sections")
        }
        try check(fallbackAccounts.count == 2 && fallbackAccounts.allSatisfy { $0.resolvedSource == .orca })
        try check(fallbackAccounts[0].fiveHourRemainingPercent == 70
                 && fallbackAccounts[0].weeklyRemainingPercent == 50)
        try check(fallbackAccounts[0].cacheLabel(timeZone: TimeZone(secondsFromGMT: 0)!) == "缓存读数 · 最后读取 01:35")
        try check(orcaFallback.remainingBalance == 70 && orcaFallback.weeklyRemainingPercent == 50)

        let invalidAgyProvider = GeminiProvider(orcaRunner: { _ in orcaData }, agyRunner: { _ in Data("broken".utf8) })
        let invalidAgyFallback = try await invalidAgyProvider.fetchUsage(config: config)
        try check(invalidAgyFallback.geminiAccounts?.count == 2
                 && invalidAgyFallback.geminiAccounts?.allSatisfy { $0.resolvedSource == .orca } == true)

        let bothFailProvider = GeminiProvider(orcaRunner: { _ in
            throw ProviderError.unsupported("无数据：orca unavailable")
        }, agyRunner: { _ in
            throw ProviderError.unsupported("无数据：agy unavailable")
        })
        do {
            _ = try await bothFailProvider.fetchUsage(config: config)
            preconditionFailure("Both sources failing must throw")
        } catch let error as ProviderError {
            try check(error.localizedDescription.contains("agy unavailable"), error.localizedDescription)
        }

        // Orca returns no accounts or bad JSON: direct single-account agy result stands.
        let emptyOrca = try json(["ok": true, "result": ["rateLimits": [
            "antigravityAccounts": [], "inactiveAntigravityReads": []
        ]]])
        try check(GeminiProvider.parseOrcaUsage(config: config, data: emptyOrca, now: now) == nil)
        try check(GeminiProvider.parseOrcaUsage(config: config, data: Data("broken".utf8), now: now) == nil)
        try check(GeminiProvider.parseOrcaUsage(config: config, data: try json(["ok": false]), now: now) == nil)
        let emptyProvider = GeminiProvider(orcaRunner: { _ in emptyOrca }, agyRunner: { _ in agyData })
        let emptyFetched = try await emptyProvider.fetchUsage(config: config)
        try check(emptyFetched.geminiAccounts == nil && emptyFetched.modelBreakdown.count == 2)

        // A roster without an active/selected account cannot be merged; keep the single-account direct card.
        let inactiveOnlyOrca = try json(["ok": true, "result": ["rateLimits": [
            "antigravityAccounts": [[
                "accountId": "acc-inactive-only", "email": "inactive@example.com",
                "rateLimits": ["status": "ok", "updatedAt": 1_798_593_399_635,
                    "buckets": [bucket("gemini-5h", group: "Gemini Models", windowMinutes: 300,
                                       usedPercent: 0, resetsAt: nil)]]
            ]],
            "inactiveAntigravityReads": []
        ]]])
        try check(GeminiProvider.parseOrcaUsage(config: config, data: inactiveOnlyOrca, now: now)?.geminiAccounts?.count == 1)
        let inactiveOnlyProvider = GeminiProvider(orcaRunner: { _ in inactiveOnlyOrca }, agyRunner: { _ in agyData })
        let inactiveOnlyFetched = try await inactiveOnlyProvider.fetchUsage(config: config)
        try check(inactiveOnlyFetched.geminiAccounts == nil && inactiveOnlyFetched.modelBreakdown.count == 2)

        // Invalid buckets and non-ok statuses never become zero or stale quota.
        let invalidPayload: [String: Any] = [
            "ok": true,
            "result": ["rateLimits": [
                "antigravityAccounts": [
                    ["accountId": "acc-bad", "email": "bad@example.com", "active": true,
                     "rateLimits": ["status": "ok", "buckets": [
                        bucket("gemini-5h", group: "Gemini Models", windowMinutes: 300, usedPercent: 120, resetsAt: nil),
                        ["id": "gemini-weekly", "group": "Gemini Models", "windowMinutes": 10080,
                         "usedPercent": true, "resetsAt": NSNull()]
                     ]]],
                    ["accountId": "acc-error", "email": "err@example.com", "active": false,
                     "rateLimits": [
                        "status": "error", "error": "failed",
                        "session": ["usedPercent": 0, "windowMinutes": 300, "resetsAt": NSNull()],
                        "weekly": ["usedPercent": 10, "windowMinutes": 10080, "resetsAt": NSNull()],
                        "buckets": [
                            bucket("gemini-5h", group: "Gemini Models", windowMinutes: 300,
                                   usedPercent: 0, resetsAt: nil)
                        ]
                     ]]
                ],
                "inactiveAntigravityReads": [["accountId": "acc-missing", "status": "not-read"]]
            ]]
        ]
        guard let invalidUsage = GeminiProvider.parseOrcaUsage(config: config, data: try json(invalidPayload), now: now),
              let invalidAccounts = invalidUsage.geminiAccounts else {
            preconditionFailure("Inactive entries alone still describe accounts")
        }
        try check(invalidAccounts.count == 3)
        try check(invalidAccounts[0].isNotRead && invalidAccounts[0].groups.isEmpty)
        try check(invalidAccounts[1].isNotRead && invalidAccounts[1].groups.isEmpty)
        try check(invalidAccounts[2].accountId == "acc-missing" && invalidAccounts[2].isNotRead)
        try check(invalidAccounts[2].displayName == "acc-miss")
        try check(invalidUsage.remainingBalance == nil && invalidUsage.weeklyRemainingPercent == nil)
        // The status summary follows the active account even when its reading is missing.
        try check(invalidUsage.geminiPrimaryAccount?.accountId == "acc-bad")

        // Status ok with only session/weekly (no buckets) still renders numbers.
        let sessionOnlyPayload: [String: Any] = [
            "ok": true,
            "result": ["rateLimits": [
                "antigravityAccounts": [
                    ["accountId": "acc-session", "email": "session@example.com", "active": true,
                     "rateLimits": [
                        "status": "ok",
                        "session": ["usedPercent": 25, "windowMinutes": 300,
                                    "resetsAt": 1_798_612_353_000],
                        "weekly": ["usedPercent": 42, "windowMinutes": 10080,
                                   "resetsAt": 1_799_199_153_000]
                     ]]
                ],
                "inactiveAntigravityReads": []
            ]]
        ]
        guard let sessionOnly = GeminiProvider.parseOrcaUsage(config: config,
                                                              data: try json(sessionOnlyPayload), now: now),
              let sessionAccount = sessionOnly.geminiAccounts?.first else {
            preconditionFailure("session/weekly-only account must parse")
        }
        try check(!sessionAccount.isNotRead && sessionAccount.groups.map(\.modelName) == ["Gemini Models"])
        try check(sessionAccount.fiveHourRemainingPercent == 75 && sessionAccount.weeklyRemainingPercent == 58)
        try check(sessionAccount.fiveHourReset == 1_798_612_353 && sessionAccount.weeklyReset == 1_799_199_153)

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
            try check(!live.modelBreakdown.isEmpty || (live.geminiAccounts?.isEmpty == false))
            let stamp = ISO8601DateFormatter().string(from: live.fetchedAt)
            func value(_ number: Double?) -> String {
                number.map { String(format: "%.2f", $0) } ?? "-"
            }
            if let accounts = live.geminiAccounts, let primary = live.geminiPrimaryAccount {
                try check(primary.resolvedSource == .agy)
                let details = accounts.map { account in
                    let updated = account.updatedAt.map { ISO8601DateFormatter().string(from: $0) } ?? "-"
                    return "\(account.displayName)=\(account.resolvedSource.rawValue):5h=\(value(account.fiveHourRemainingPercent)),7d=\(value(account.weeklyRemainingPercent)),updated=\(updated)"
                }.joined(separator: "; ")
                print("Live usage at \(stamp): primary=\(primary.resolvedSource.rawValue) label=\(primary.cacheLabel() ?? "-"); accounts=[\(details)]")
            } else {
                print("Live usage at \(stamp): single-account 5h=\(value(live.remainingBalance)) 7d=\(value(live.weeklyRemainingPercent))")
            }
        }

        print("Gemini usage checks passed: agy direct read, orca roster merge, orca fallback, both model groups, zero quotas, no-data handling")
    }
}
