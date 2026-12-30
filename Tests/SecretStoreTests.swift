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

final class MockKeychainBackend: SecretBackend, SecretBackendListing {
    var values: [String: String]
    var readError: SecretStoreError?
    var delay: TimeInterval = 0
    private(set) var listCalls = 0
    private(set) var readCalls = 0
    private(set) var writeCalls = 0
    private(set) var deleteCalls = 0

    init(values: [String: String] = [:]) {
        self.values = values
    }

    private func wait() {
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
    }

    func accounts() throws -> [String] {
        wait()
        listCalls += 1
        return Array(values.keys)
    }

    func read(account: String) throws -> String? {
        wait()
        readCalls += 1
        if let readError { throw readError }
        return values[account]
    }

    func write(_ value: String, account: String) throws {
        writeCalls += 1
        values[account] = value
    }

    func delete(account: String) throws {
        deleteCalls += 1
        values.removeValue(forKey: account)
    }
}

func posixMode(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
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

        func withTempStore(_ body: (URL) async throws -> Void) async throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("tokentracker-secretstore-\(UUID().uuidString)", isDirectory: true)
            let storeDirectory = root.appendingPathComponent("TokenTracker", isDirectory: true)
            let fileURL = storeDirectory.appendingPathComponent("secrets.json")
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                       ofItemAtPath: storeDirectory.path)
                try? FileManager.default.removeItem(at: root)
            }
            try await body(fileURL)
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

        // R4: a background read returns the stored value without blocking the caller thread.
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

        // R1/R4: FileBackend round-trip with 0700 directory and 0600 file.
        try await withTempStore { fileURL in
            let backend = FileBackend(fileURL: fileURL)
            try check(backend.read(account: "apikey_deepseek") == nil)
            try backend.write("sk-file-deepseek", account: "apikey_deepseek")
            try backend.write("sk-file-minimax", account: "apikey_minimax")
            try check(backend.read(account: "apikey_deepseek") == "sk-file-deepseek")
            try check(backend.read(account: "apikey_minimax") == "sk-file-minimax")
            try check(FileManager.default.fileExists(atPath: fileURL.path))
            let fileMode = try posixMode(fileURL)
            let directoryMode = try posixMode(fileURL.deletingLastPathComponent())
            try check(fileMode == 0o600, "secrets.json must be 0600")
            try check(directoryMode == 0o700, "store directory must be 0700")

            try backend.delete(account: "apikey_deepseek")
            try check(backend.read(account: "apikey_deepseek") == nil)
            try check(backend.read(account: "apikey_minimax") == "sk-file-minimax")
        }

        // R4: empty and corrupt JSON read as an empty store and can be overwritten.
        try await withTempStore { fileURL in
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data().write(to: fileURL)
            let backend = FileBackend(fileURL: fileURL)
            try check(backend.read(account: "apikey_deepseek") == nil)
            try backend.write("sk-after-empty", account: "apikey_deepseek")
            try check(backend.read(account: "apikey_deepseek") == "sk-after-empty")

            try Data("{not-json".utf8).write(to: fileURL)
            try check(backend.read(account: "apikey_deepseek") == nil, "corrupt JSON must not throw")
            try backend.write("sk-recovered", account: "apikey_deepseek")
            try check(backend.read(account: "apikey_deepseek") == "sk-recovered")
            let fileMode = try posixMode(fileURL)
            try check(fileMode == 0o600)
        }

        // R4: a failed atomic write leaves the previous value and no temp file behind.
        try await withDefaults { defaults in
            try await withTempStore { fileURL in
                var backend = FileBackend(fileURL: fileURL)
                try backend.write("sk-old", account: "apikey_deepseek")
                backend.beforeReplace = {
                    throw FileSecretError(operation: "写入", reason: "injected")
                }
                let store = SecretStore(backend: backend, defaults: defaults)
                var threw = false
                do {
                    try store.save("sk-new", for: "deepseek")
                } catch {
                    threw = true
                }
                try check(threw)
                backend.beforeReplace = nil
                try check(store.read(for: "deepseek") == "sk-old", "failed write must keep old value")
                let names = try FileManager.default.contentsOfDirectory(
                    atPath: fileURL.deletingLastPathComponent().path)
                try check(names == ["secrets.json"], "failed write must clean up the temp file")
            }
        }

        // R2/R4: one-time Keychain import writes the file; later launches never touch the Keychain.
        try await withDefaults { defaults in
            try await withTempStore { fileURL in
                let keychain = MockKeychainBackend(values: [
                    "apikey_deepseek": "sk-kc-deepseek",
                    "apikey_minimax": "sk-kc-minimax",
                    "other_unrelated": "sk-ignore",
                ])
                let store = SecretStore(backend: FileBackend(fileURL: fileURL),
                                        legacyBackend: keychain, defaults: defaults)
                let outcome = await store.migrateFromKeychainIfNeeded(timeout: 2)
                try check(outcome == .migrated(2))
                try check(keychain.listCalls == 1)
                try check(keychain.readCalls == 2, "only apikey_ accounts are imported")
                let fileMode = try posixMode(fileURL)
                let directoryMode = try posixMode(fileURL.deletingLastPathComponent())
                try check(fileMode == 0o600)
                try check(directoryMode == 0o700)
                try check(store.read(for: "deepseek") == "sk-kc-deepseek")
                try check(store.read(for: "minimax") == "sk-kc-minimax")

                keychain.values["apikey_deepseek"] = "sk-kc-changed"
                let listCalls = keychain.listCalls
                let readCalls = keychain.readCalls
                let restarted = SecretStore(backend: FileBackend(fileURL: fileURL),
                                            legacyBackend: keychain, defaults: defaults)
                let second = await restarted.migrateFromKeychainIfNeeded(timeout: 2)
                try check(second == .alreadyMigrated)
                try check(keychain.listCalls == listCalls && keychain.readCalls == readCalls,
                          "existing secrets.json must not touch the Keychain")
                try check(restarted.read(for: "deepseek") == "sk-kc-deepseek")

                try restarted.save("sk-new-deepseek", for: "deepseek")
                try check(restarted.read(for: "deepseek") == "sk-new-deepseek")
                try restarted.delete(for: "minimax")
                try check(restarted.read(for: "minimax") == nil)
                try check(keychain.values["apikey_deepseek"] == "sk-kc-changed")
                try check(keychain.values["apikey_minimax"] == "sk-kc-minimax")
                try check(keychain.writeCalls == 0 && keychain.deleteCalls == 0,
                          "writes and deletes must not touch the Keychain")
                try check(keychain.values["other_unrelated"] == "sk-ignore")
            }
        }

        // R2/R4: an empty Keychain still creates the file so future launches skip it.
        try await withDefaults { defaults in
            try await withTempStore { fileURL in
                let keychain = MockKeychainBackend()
                let store = SecretStore(backend: FileBackend(fileURL: fileURL),
                                        legacyBackend: keychain, defaults: defaults)
                let outcome = await store.migrateFromKeychainIfNeeded(timeout: 2)
                try check(outcome == .migrated(0))
                try check(FileManager.default.fileExists(atPath: fileURL.path))
                let fileMode = try posixMode(fileURL)
                try check(fileMode == 0o600)
                let second = await store.migrateFromKeychainIfNeeded(timeout: 2)
                try check(second == .alreadyMigrated)
                try check(keychain.listCalls == 1)
            }
        }

        // R4: a failed Keychain read leaves no file so the next launch retries.
        try await withDefaults { defaults in
            try await withTempStore { fileURL in
                let keychain = MockKeychainBackend(values: ["apikey_deepseek": "sk-fail"])
                keychain.readError = SecretStoreError(operation: "读取", status: errSecInteractionNotAllowed)
                let store = SecretStore(backend: FileBackend(fileURL: fileURL),
                                        legacyBackend: keychain, defaults: defaults)
                let outcome = await store.migrateFromKeychainIfNeeded(timeout: 2)
                try check(outcome == .failed(["apikey_deepseek"]))
                try check(!FileManager.default.fileExists(atPath: fileURL.path))
            }
        }

        // R4: a stuck Keychain import reports timedOut and leaves no file.
        try await withDefaults { defaults in
            try await withTempStore { fileURL in
                let keychain = MockKeychainBackend(values: ["apikey_deepseek": "sk-slow"])
                keychain.delay = 0.2
                let store = SecretStore(backend: FileBackend(fileURL: fileURL),
                                        legacyBackend: keychain, defaults: defaults)
                let outcome = await store.migrateFromKeychainIfNeeded(timeout: 0.05)
                try check(outcome == .timedOut)
                try check(!FileManager.default.fileExists(atPath: fileURL.path))
                try await Task.sleep(nanoseconds: 600_000_000)
            }
        }

        // R2: legacy UserDefaults entries migrate into the file backend.
        try await withDefaults { defaults in
            try await withTempStore { fileURL in
                defaults.set("sk-legacy-file", forKey: "apikey_deepseek")
                let store = SecretStore(backend: FileBackend(fileURL: fileURL), defaults: defaults)
                let failures = store.migrateLegacyDefaults()
                try check(failures.isEmpty)
                try check(store.read(for: "deepseek") == "sk-legacy-file")
                try check(defaults.string(forKey: "apikey_deepseek") == nil)
                let fileMode = try posixMode(fileURL)
                try check(fileMode == 0o600)
            }
        }

        // R2: fallback reads must not create secrets.json before the Keychain import runs.
        try await withDefaults { defaults in
            try await withTempStore { fileURL in
                defaults.set("sk-pending", forKey: "apikey_deepseek")
                let keychain = MockKeychainBackend()
                let store = SecretStore(backend: FileBackend(fileURL: fileURL),
                                        legacyBackend: keychain, defaults: defaults)
                try check(store.read(for: "deepseek") == "sk-pending")
                try check(!FileManager.default.fileExists(atPath: fileURL.path))
                try check(defaults.string(forKey: "apikey_deepseek") == "sk-pending")
            }
        }

        // R1: the default path is the Application Support file.
        let defaultPath = FileBackend.defaultFileURL.path
        try check(defaultPath.hasSuffix("Library/Application Support/TokenTracker/secrets.json"), defaultPath)

        print("SecretStore tests passed")
    }
}
