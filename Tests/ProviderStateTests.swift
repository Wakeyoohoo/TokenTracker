import Foundation

@main
struct ProviderStateTests {
    static func main() {
        let providerId = "minimax"
        let lastSuccess = Date(timeIntervalSince1970: 1_790_985_600)
        func data(at date: Date) -> UsageData {
            var usage = UsageData.empty(providerId: providerId, providerName: "MiniMax")
            usage.currency = "Percent"
            usage.remainingBalance = 100
            usage.weeklyRemainingPercent = 100
            usage.fetchedAt = date
            return usage
        }

        var states: [String: ProviderLoadState] = [:]
        var usage: [String: UsageData] = [:]
        let timeoutMessage = "凭据读取超时，用量暂不可用"

        // Timeout first, with no payload yet: the card may show the failure.
        ProviderLoadState.apply(.failure(timeoutMessage),
                                for: providerId, states: &states, usage: &usage)
        precondition(states[providerId] == .failed(timeoutMessage))
        precondition(ProviderLoadState.cardStatus(providerId, states: states, usage: usage)
            == .unavailable(message: timeoutMessage))

        // Success later must clear that failure and render the data.
        ProviderLoadState.apply(.success(data(at: lastSuccess)), for: providerId,
                                states: &states, usage: &usage)
        precondition(states[providerId] == .ok)
        precondition(usage[providerId]?.remainingBalance == 100)
        precondition(ProviderLoadState.cardStatus(providerId, states: states, usage: usage) == .fresh)

        // Success then failure: keep the payload, show its age instead of a banner.
        ProviderLoadState.apply(.failure("网络请求超时"), for: providerId,
                                states: &states, usage: &usage)
        precondition(states[providerId] == .failed("网络请求超时"))
        precondition(usage[providerId]?.fetchedAt == lastSuccess)
        precondition(usage[providerId]?.remainingBalance == 100)
        precondition(ProviderLoadState.cardStatus(providerId, states: states, usage: usage)
            == .stale(lastUpdated: lastSuccess))

        // Refreshing again keeps the previous payload visible.
        states[providerId] = .reading
        precondition(ProviderLoadState.cardStatus(providerId, states: states, usage: usage) == .fresh)

        // A provider that never loaded has neither data nor a banner.
        precondition(ProviderLoadState.cardStatus("deepseek", states: states, usage: usage) == .loading)

        print("Provider state tests passed: timeout→success clears the banner, success→failure keeps stale data with its timestamp")
    }
}
