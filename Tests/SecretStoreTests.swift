import Foundation
import Security

final class MemoryBackend: SecretBackend {
    var values: [String: String] = [:]
    var readError: SecretStoreError?
    var writeError: SecretStoreError?
    var deleteError: SecretStoreError?

    func read(account: String) throws -> String? {
        if let error = readError { throw error }
        return values[account]
    }

    func write(_ value: String, account: String) throws {
        if let error = writeError { throw error }
        values[account] = value
    }

    func delete(account: String) throws {
        if let error = deleteError { throw error }
        values.removeValue(forKey: account)
    }
}

final class BlockingBackend: SecretBackend {
    let delay: TimeInterval

    init(delay: TimeInterval) { self.delay = delay }

    func read(account: String) throws -> String? {
        Thread.sleep(forTimeInterval: delay)
        return "late"
    }

    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@main
struct SecretStoreTests {
    static func main() async throws {
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "") throws {
            let passed = try condition()
            precondition(passed, message)
        }

        func withDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
            let suite = "com.tokentracker.tests.secretstore.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else {
                preconditionFailure("Cannot create test defaults suite")
            }
            defaults.removePersistentDomain(forName: suite)
            defer { defaults.removePersistentDomain(forName: suite) }
            try await body(defaults)
        }

        // R1/R5: write, read, delete round-trip; UserDefaults never receives the value.
        try await withDefaults { defaults in
            let backend = MemoryBackend()
            let store = SecretStore(backend: backend, defaults: defaults)

            try store.save("sk-live-deepseek", for: "deepseek")
            try check(store.read(for: "deepseek") == "sk-live-deepseek")
            try check(backend.values["apikey_deepseek"] == "sk-live-deepseek")
            try check(defaults.string(forKey: "apikey_deepseek") == nil, "save must not write UserDefaults")

            try store.delete(for: "deepseek")
            try check(store.read(for: "deepseek") == nil)
            try check(backend.values["apikey_deepseek"] == nil, "delete must remove the Keychain item")
        }

        // R2/R5: launch migration moves every legacy key and clears defaults.
        try await withDefaults { defaults in
            defaults.set("sk-legacy-deepseek", forKey: "apikey_deepseek")
            defaults.set("sk-legacy-minimax", forKey: "apikey_minimax")
            defaults.set("", forKey: "apikey_empty")
            let backend = MemoryBackend()
            let store = SecretStore(backend: backend, defaults: defaults)

            let failures = store.migrateLegacyDefaults()
            try check(failures.isEmpty, "healthy Keychain must migrate every key")
            try check(backend.values["apikey_deepseek"] == "sk-legacy-deepseek")
            try check(backend.values["apikey_minimax"] == "sk-legacy-minimax")
            try check(defaults.string(forKey: "apikey_deepseek") == nil)
            try check(defaults.string(forKey: "apikey_minimax") == nil)
            try check(defaults.string(forKey: "apikey_empty") == nil, "empty legacy values are discarded")
        }

        // R3/R5: reading a legacy value migrates it on the spot.
        try await withDefaults { defaults in
            defaults.set("sk-read-legacy", forKey: "apikey_deepseek")
            let backend = MemoryBackend()
            let store = SecretStore(backend: backend, defaults: defaults)

            try check(store.read(for: "deepseek") == "sk-read-legacy")
            try check(backend.values["apikey_deepseek"] == "sk-read-legacy")
            try check(defaults.string(forKey: "apikey_deepseek") == nil)
        }

        // R2/R5: Keychain failure keeps the old value and surfaces the account name, not the secret.
        try await withDefaults { defaults in
            defaults.set("sk-fallback", forKey: "apikey_deepseek")
            let backend = MemoryBackend()
            let failure = SecretStoreError(operation: "读取", status: errSecInteractionNotAllowed)
            backend.readError = failure
            backend.writeError = SecretStoreError(operation: "写入", status: errSecInteractionNotAllowed)
            let store = SecretStore(backend: backend, defaults: defaults)

            try check(store.read(for: "deepseek") == "sk-fallback", "Keychain failure must fall back to legacy")
            try check(defaults.string(forKey: "apikey_deepseek") == "sk-fallback")
            try check(backend.values.isEmpty)

            var saveThrew = false
            do {
                try store.save("sk-new", for: "minimax")
            } catch {
                saveThrew = true
            }
            try check(saveThrew)
            try check(defaults.string(forKey: "apikey_minimax") == nil, "a failed write must not store plaintext")

            let failures = store.migrateLegacyDefaults()
            try check(failures == ["apikey_deepseek"])
            try check(defaults.string(forKey: "apikey_deepseek") == "sk-fallback")

            let description = failure.localizedDescription
            try check(description.contains("-25308"))
            try check(!description.contains("sk-fallback"), "errors must not leak the secret")
        }

        // R5: an existing Keychain value wins over a stale plaintext copy.
        try await withDefaults { defaults in
            defaults.set("sk-stale", forKey: "apikey_deepseek")
            let backend = MemoryBackend()
            backend.values["apikey_deepseek"] = "sk-current"
            let store = SecretStore(backend: backend, defaults: defaults)

            let failures = store.migrateLegacyDefaults()
            try check(failures.isEmpty)
            try check(backend.values["apikey_deepseek"] == "sk-current")
            try check(defaults.string(forKey: "apikey_deepseek") == nil)
        }

        // R5: a failed Keychain delete still erases the plaintext copy.
        try await withDefaults { defaults in
            defaults.set("sk-delete", forKey: "apikey_deepseek")
            let backend = MemoryBackend()
            backend.deleteError = SecretStoreError(operation: "删除", status: errSecInteractionNotAllowed)
            let store = SecretStore(backend: backend, defaults: defaults)

            var deleteThrew = false
            do {
                try store.delete(for: "deepseek")
            } catch {
                deleteThrew = true
            }
            try check(deleteThrew)
            try check(defaults.string(forKey: "apikey_deepseek") == nil)
        }

        // R6: a background read returns the Keychain value without blocking the caller thread.
        try await withDefaults { defaults in
            let backend = MemoryBackend()
            backend.values["apikey_deepseek"] = "sk-async"
            let store = SecretStore(backend: backend, defaults: defaults)

            let outcome = await store.read(for: "deepseek", timeout: 2)
            try check(outcome == .value("sk-async"))
        }

        // R6: a stuck Keychain call is reported as timedOut at the deadline.
        try await withDefaults { defaults in
            let store = SecretStore(backend: BlockingBackend(delay: 2), defaults: defaults)

            let started = Date()
            let outcome = await store.read(for: "deepseek", timeout: 0.2)
            try check(outcome == .timedOut)
            try check(Date().timeIntervalSince(started) < 1.5, "timeout must not wait for the blocked call")

            defaults.set("sk-legacy-blocked", forKey: "apikey_deepseek")
            let migration = await store.migrateLegacyDefaults(timeout: 0.2)
            try check(migration == nil, "migration must report an unanswered Keychain")
        }

        // R6: an ACL/auth failure is distinguishable from a missing item.
        try await withDefaults { defaults in
            let backend = MemoryBackend()
            backend.readError = SecretStoreError(operation: "读取", status: errSecAuthFailed)
            let store = SecretStore(backend: backend, defaults: defaults)

            let outcome = await store.read(for: "deepseek", timeout: 2)
            try check(outcome == .authFailed(errSecAuthFailed))
        }

        // R6: a locked Keychain / missing UI is also an auth failure, not "no item".
        try await withDefaults { defaults in
            let backend = MemoryBackend()
            backend.readError = SecretStoreError(operation: "读取", status: errSecInteractionNotAllowed)
            let store = SecretStore(backend: backend, defaults: defaults)

            let outcome = await store.read(for: "deepseek", timeout: 2)
            try check(outcome == .authFailed(errSecInteractionNotAllowed))
        }

        // R6: zero disables the read entirely, giving the degraded UI a deterministic trigger.
        try await withDefaults { defaults in
            let store = SecretStore(backend: MemoryBackend(), defaults: defaults)
            let outcome = await store.read(for: "deepseek", timeout: 0)
            try check(outcome == .timedOut)
        }

        print("SecretStore tests passed")
    }
}
