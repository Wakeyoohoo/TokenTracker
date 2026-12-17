import Foundation

/// Why a fetch stopped. Only transient network failures are retried; Keychain
/// failures need a human, so they abort immediately.
enum FetchFailureKind: Equatable {
    case transientNetwork
    case keychain
    case nonRetryable
}

struct FetchFailure: Equatable {
    let kind: FetchFailureKind
    let code: String
    let message: String

    var isRetryable: Bool { kind == .transientNetwork }
}

enum FetchAttempt {
    case success(UsageData)
    case failure(FetchFailure)
}

enum FetchRetryOutcome {
    case succeeded(UsageData, attempts: Int)
    case exhausted(FetchFailure, attempts: Int)
    case aborted(FetchFailure)
    case cancelled
}

struct FetchRetryPolicy: Equatable {
    let delays: [TimeInterval]
    static let `default` = FetchRetryPolicy(delays: [5, 15, 45, 120])
    var maxRetries: Int { delays.count }
}

/// Maps URLSession/provider errors to retry decisions.
enum FetchFailureClassifier {
    // timeout, DNS, connect, connection lost, offline, TLS trust/chain.
    private static let transientCodes: Set<Int> = [
        -1001, -1003, -1004, -1005, -1006, -1009,
        -1200, -1201, -1202, -1203, -1204, -1205, -1206,
    ]

    static func classify(_ error: Error) -> FetchFailure {
        if let urlError = error as? URLError {
            let code = urlError.code.rawValue
            return FetchFailure(kind: transientCodes.contains(code) ? .transientNetwork : .nonRetryable,
                                code: "\(code)",
                                message: urlError.localizedDescription)
        }
        let nsError = error as NSError
        return FetchFailure(kind: .nonRetryable,
                            code: "\(nsError.domain):\(nsError.code)",
                            message: nsError.localizedDescription)
    }

    /// 408/429/5xx are transient; other HTTP statuses usually mean auth or parsing.
    static func http(status: Int, message: String) -> FetchFailure {
        let transient = status == 408 || status == 429 || (500...599).contains(status)
        return FetchFailure(kind: transient ? .transientNetwork : .nonRetryable,
                            code: "http-\(status)",
                            message: message)
    }
}

/// Stable log lines so acceptance can grep attempts, delays and outcomes.
enum FetchRetryLogFormat {
    static func retry(providerName: String, providerId: String, retry: Int, maxRetries: Int,
                      delay: TimeInterval, failure: FetchFailure) -> String {
        "[FetchRetry] provider=\(providerName) id=\(providerId) action=retry retry=\(retry)/\(maxRetries)"
            + " delay=\(format(delay))s code=\(failure.code) message=\(failure.message)"
    }

    static func success(providerName: String, providerId: String, attempts: Int) -> String {
        "[FetchRetry] provider=\(providerName) id=\(providerId) action=success attempts=\(attempts)"
    }

    static func giveUp(providerName: String, providerId: String, retries: Int,
                       attempts: Int, failure: FetchFailure) -> String {
        "[FetchRetry] provider=\(providerName) id=\(providerId) action=give-up retries=\(retries)"
            + " attempts=\(attempts) code=\(failure.code) message=\(failure.message)"
    }

    static func abort(providerName: String, providerId: String,
                      failure: FetchFailure, cdhash: String?) -> String {
        if failure.kind == .keychain {
            return "取数中止：钥匙串授权被拒（CDHash \(cdhash ?? "unknown")）；"
                + "provider=\(providerName) id=\(providerId) code=\(failure.code) message=\(failure.message)"
        }
        return "[FetchRetry] provider=\(providerName) id=\(providerId) action=abort code=\(failure.code)"
            + " message=\(failure.message)"
    }

    private static func format(_ delay: TimeInterval) -> String {
        delay == delay.rounded() ? String(Int(delay)) : String(format: "%.1f", delay)
    }
}

struct FetchRetryLog {
    let sink: (String) -> Void

    func retry(providerName: String, providerId: String, retry: Int, maxRetries: Int,
               delay: TimeInterval, failure: FetchFailure) {
        sink(FetchRetryLogFormat.retry(providerName: providerName, providerId: providerId,
                                       retry: retry, maxRetries: maxRetries,
                                       delay: delay, failure: failure))
    }

    func success(providerName: String, providerId: String, attempts: Int) {
        sink(FetchRetryLogFormat.success(providerName: providerName, providerId: providerId,
                                         attempts: attempts))
    }

    func giveUp(providerName: String, providerId: String, retries: Int,
                attempts: Int, failure: FetchFailure) {
        sink(FetchRetryLogFormat.giveUp(providerName: providerName, providerId: providerId,
                                        retries: retries, attempts: attempts, failure: failure))
    }

    func abort(providerName: String, providerId: String,
               failure: FetchFailure, cdhash: String?) {
        sink(FetchRetryLogFormat.abort(providerName: providerName, providerId: providerId,
                                       failure: failure, cdhash: cdhash))
    }
}

/// Runs one provider's backoff sequence. `sleep` is injected so tests can
/// assert the delays without waiting; `initialFailure` is supplied when the
/// caller already consumed the first attempt.
struct FetchRetryEngine {
    let policy: FetchRetryPolicy
    let sleep: (TimeInterval) async -> Void
    let log: FetchRetryLog
    let cdhash: () -> String?

    init(policy: FetchRetryPolicy = .default,
         sleep: @escaping (TimeInterval) async -> Void,
         log: FetchRetryLog,
         cdhash: @escaping () -> String? = { nil }) {
        self.policy = policy
        self.sleep = sleep
        self.log = log
        self.cdhash = cdhash
    }

    @MainActor
    func run(providerName: String, providerId: String,
             initialFailure: FetchFailure? = nil,
             attempt: () async -> FetchAttempt) async -> FetchRetryOutcome {
        var attempts = 1
        var result: FetchAttempt
        if let initialFailure {
            result = .failure(initialFailure)
        } else {
            result = await attempt()
        }

        while true {
            if Task.isCancelled { return .cancelled }
            switch result {
            case .success(let data):
                if attempts > 1 {
                    log.success(providerName: providerName, providerId: providerId, attempts: attempts)
                }
                return .succeeded(data, attempts: attempts)
            case .failure(let failure):
                guard failure.isRetryable else {
                    log.abort(providerName: providerName, providerId: providerId,
                              failure: failure, cdhash: cdhash())
                    return .aborted(failure)
                }
                let retry = attempts
                guard retry <= policy.delays.count else {
                    log.giveUp(providerName: providerName, providerId: providerId,
                               retries: policy.delays.count, attempts: attempts, failure: failure)
                    return .exhausted(failure, attempts: attempts)
                }
                let delay = policy.delays[retry - 1]
                log.retry(providerName: providerName, providerId: providerId,
                          retry: retry, maxRetries: policy.maxRetries,
                          delay: delay, failure: failure)
                await sleep(delay)
                if Task.isCancelled { return .cancelled }
                attempts += 1
                result = await attempt()
            }
        }
    }
}
