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

@main
struct SecretStoreTests {
    static func main() throws {
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "") throws {
            let passed = try condition()
            precondition(passed, message)
        }

        func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
            let suite = "com.tokentracker.tests.secretstore.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else {
                preconditionFailure("Cannot create test defaults suite")
            }
            defaults.removePersistentDomain(forName: suite)
            defer { defaults.removePersistentDomain(forName: suite) }
            try body(defaults)
        }

        // R1/R5: write, read, delete round-trip; UserDefaults never receives the value.
        try withDefaults { defaults in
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
        try withDefaults { defaults in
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
        try withDefaults { defaults in
            defaults.set("sk-read-legacy", forKey: "apikey_deepseek")
            let backend = MemoryBackend()
            let store = SecretStore(backend: backend, defaults: defaults)

            try check(store.read(for: "deepseek") == "sk-read-legacy")
            try check(backend.values["apikey_deepseek"] == "sk-read-legacy")
            try check(defaults.string(forKey: "apikey_deepseek") == nil)
        }

        // R2/R5: Keychain failure keeps the old value and surfaces the account name, not the secret.
        try withDefaults { defaults in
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
        try withDefaults { defaults in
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
        try withDefaults { defaults in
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

        print("SecretStore tests passed")
    }
}
