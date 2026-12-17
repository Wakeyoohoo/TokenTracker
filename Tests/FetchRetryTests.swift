import Foundation
import Security
import Darwin

@main
struct FetchRetryTests {
    static func main() async {
        var failures = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            if condition() {
                print("PASS: \(message)")
            } else {
                failures += 1
                print("FAIL: \(message)")
            }
        }

        var sample = UsageData.empty(providerId: "deepseek", providerName: "DeepSeek")
        sample.remainingBalance = 42
        sample.totalQuota = 100

        // 1. Real closed-port stub: 5 attempts (initial + 4 retries), increasing delays.
        let networkFailure = await probeClosedPort()
        check(networkFailure.kind == .transientNetwork,
              "127.0.0.1:1 classifies as transient network (code \(networkFailure.code))")

        var slept: [TimeInterval] = []
        var lines: [String] = []
        let engine = FetchRetryEngine(sleep: { slept.append($0) },
                                      log: FetchRetryLog { lines.append($0) },
                                      cdhash: { "testcdhash" })
        let exhausted = await engine.run(providerName: "DeepSeek", providerId: "deepseek") {
            .failure(await probeClosedPort())
        }
        if case .exhausted(let finalFailure, let attempts) = exhausted {
            check(attempts == 5, "closed-port run makes 5 attempts (initial + 4 retries)")
            check(finalFailure.code == networkFailure.code, "give-up reports the last network code")
        } else {
            check(false, "closed-port run must exhaust")
        }
        check(slept == [5, 15, 45, 120], "retry delays are 5s, 15s, 45s, 120s")
        let retryLines = lines.filter { $0.contains("action=retry") }
        check(retryLines.count == 4, "exactly 4 retry log lines")
        check(lines.filter { $0.contains("action=give-up") }.count == 1, "exactly 1 give-up log line")
        check(retryLines.first?.contains("retry=1/4") == true
              && retryLines.first?.contains("delay=5s") == true, "first retry logs 1/4 at 5s")
        check(retryLines.last?.contains("retry=4/4") == true
              && retryLines.last?.contains("delay=120s") == true, "last retry logs 4/4 at 120s")
        check(lines.allSatisfy { $0.contains("provider=DeepSeek") && $0.contains("id=deepseek") },
              "every log line carries the provider name and id")
        check(lines.allSatisfy { $0.contains("code=") }, "every log line carries an error code")
        lines.forEach { print("LOG \($0)") }

        // 2. Success on the second attempt stops the loop after one retry.
        slept = []
        lines = []
        var calls = 0
        let successEngine = FetchRetryEngine(sleep: { slept.append($0) },
                                             log: FetchRetryLog { lines.append($0) })
        let succeeded = await successEngine.run(providerName: "DeepSeek", providerId: "deepseek") {
            calls += 1
            if calls == 1 {
                return .failure(FetchFailure(kind: .transientNetwork, code: "-1004", message: "stub down"))
            }
            return .success(sample)
        }
        if case .succeeded(_, let attempts) = succeeded {
            check(attempts == 2, "success run reports 2 attempts")
        } else {
            check(false, "success run must succeed")
        }
        check(calls == 2, "fetch closure called twice (first fail, second success)")
        check(slept == [5], "success run sleeps once for 5s")
        check(lines.filter { $0.contains("action=retry") }.count == 1, "success run logs exactly 1 retry")
        check(lines.filter { $0.contains("action=success") }.count == 1, "success run logs success")
        check(lines.filter { $0.contains("action=give-up") }.isEmpty, "success run never gives up")
        lines.forEach { print("LOG \($0)") }

        // 3. Keychain auth failure: no retry, explicit abort with CDHash.
        slept = []
        lines = []
        var keychainCalls = 0
        let keychainEngine = FetchRetryEngine(sleep: { slept.append($0) },
                                              log: FetchRetryLog { lines.append($0) },
                                              cdhash: { "testcdhash" })
        let aborted = await keychainEngine.run(providerName: "DeepSeek", providerId: "deepseek") {
            keychainCalls += 1
            return .failure(FetchFailure(kind: .keychain, code: "\(errSecAuthFailed)",
                                         message: "ACL denied"))
        }
        if case .aborted = aborted {
            print("PASS: keychain failure aborts")
        } else {
            check(false, "keychain failure must abort")
        }
        check(keychainCalls == 1, "keychain failure is attempted once, not retried")
        check(slept.isEmpty, "keychain failure never sleeps/retries")
        check(lines.filter { $0.contains("action=retry") }.isEmpty, "keychain failure logs no retry")
        let abortLine = lines.first { $0.contains("取数中止：钥匙串授权被拒") }
        check(abortLine != nil, "keychain failure logs the explicit abort line")
        check(abortLine?.contains("CDHash testcdhash") == true, "abort line includes the CDHash")
        check(abortLine?.contains("code=-25293") == true, "abort line includes errSecAuthFailed")
        check(abortLine?.contains("provider=DeepSeek") == true, "abort line includes the provider name")
        lines.forEach { print("LOG \($0)") }

        // 4. Caller already consumed the first attempt: the engine must not repeat it.
        slept = []
        lines = []
        var retryCalls = 0
        let resumedEngine = FetchRetryEngine(sleep: { slept.append($0) },
                                             log: FetchRetryLog { lines.append($0) })
        let resumed = await resumedEngine.run(
            providerName: "DeepSeek", providerId: "deepseek",
            initialFailure: FetchFailure(kind: .transientNetwork, code: "-1004", message: "initial failure")
        ) {
            retryCalls += 1
            return .failure(FetchFailure(kind: .transientNetwork, code: "-1004", message: "still down"))
        }
        if case .exhausted(_, let attempts) = resumed {
            check(attempts == 5, "resumed run totals 5 attempts")
        } else {
            check(false, "resumed run must exhaust")
        }
        check(retryCalls == 4, "resumed run performs exactly 4 retries, not 5 fetches")
        check(slept == [5, 15, 45, 120], "resumed run uses the full backoff schedule")
        lines.forEach { print("LOG \($0)") }

        print(failures == 0 ? "FetchRetry tests passed" : "FetchRetry tests failed: \(failures)")
        exit(failures == 0 ? 0 : 1)
    }

    static func probeClosedPort() async -> FetchFailure {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:1/")!)
        request.timeoutInterval = 2
        do {
            _ = try await URLSession.shared.data(for: request)
            return FetchFailure(kind: .nonRetryable, code: "unexpected-success",
                                message: "127.0.0.1:1 answered")
        } catch {
            return FetchFailureClassifier.classify(error)
        }
    }
}
