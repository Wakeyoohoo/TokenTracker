import Foundation
import Security
import os

/// Keychain failure with a readable reason. Never carries the secret value.
struct SecretStoreError: LocalizedError {
    let operation: String
    let status: OSStatus

    var errorDescription: String? {
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "未知错误"
        return "Keychain \(operation)失败（OSStatus \(status)）：\(detail)"
    }
}

/// Keychain access seam so tests can exercise failure paths without touching the login keychain.
protocol SecretBackend {
    func read(account: String) throws -> String?
    func write(_ value: String, account: String) throws
    func delete(account: String) throws
}

/// Legacy backends that can enumerate accounts for the one-time import into the file backend.
protocol SecretBackendListing {
    func accounts() throws -> [String]
}

/// Result of a background read. `timedOut` means the value is unknown because the
/// system call never returned; `authFailed` means the Keychain refused this binary
/// (usually a CDHash/ACL mismatch) and retrying will only re-prompt.
enum SecretReadOutcome: Equatable {
    case value(String?)
    case timedOut
    case authFailed(OSStatus)
}

/// Result of the one-time Keychain import into the file store.
enum KeychainMigrationOutcome: Equatable {
    /// `secrets.json` already exists; the Keychain was not touched.
    case alreadyMigrated
    /// A new `secrets.json` was written with this many non-empty entries.
    case migrated(Int)
    /// Listed accounts failed to read; no file was written so the next launch retries.
    case failed([String])
    case timedOut
}

private enum KeychainReadDetail: Equatable {
    case value(String?)
    case authFailed(OSStatus)
}

private enum TimeoutResult<Value> {
    case finished(Value)
    case timedOut
}

/// Lets the worker and the deadline race for the single continuation; the loser is dropped.
private final class RaceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

struct KeychainBackend: SecretBackend, SecretBackendListing {
    let service: String

    init(service: String = "com.tokentracker.keys") {
        self.service = service
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read(account: String) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
                throw SecretStoreError(operation: "读取", status: errSecDecode)
            }
            return value
        case errSecItemNotFound:
            return nil
        default:
            throw SecretStoreError(operation: "读取", status: status)
        }
    }

    func write(_ value: String, account: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw SecretStoreError(operation: "写入", status: errSecParam)
        }
        var attributes = baseQuery(account: account)
        attributes[kSecValueData as String] = data
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(baseQuery(account: account) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else {
            throw SecretStoreError(operation: "写入", status: status)
        }
    }

    func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError(operation: "删除", status: status)
        }
    }

    /// Returns account names only (no secret data), so listing does not decrypt any item.
    func accounts() throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            let items = result as? [[String: Any]] ?? []
            return items.compactMap { $0[kSecAttrAccount as String] as? String }
        case errSecItemNotFound:
            return []
        default:
            throw SecretStoreError(operation: "枚举", status: status)
        }
    }
}

/// Secrets live in `secrets.json`; the Keychain is only read once to import legacy items
/// while the file is absent. Legacy plaintext UserDefaults keys are a last-resort fallback.
final class SecretStore {
    static let shared = SecretStore(backend: FileBackend(), legacyBackend: KeychainBackend())

    static let legacyPrefix = "apikey_"

    private let backend: SecretBackend
    private let legacyBackend: SecretBackend?
    private let defaults: UserDefaults
    private let logger = Logger(subsystem: "com.tokentracker", category: "SecretStore")

    init(backend: SecretBackend = FileBackend(),
         legacyBackend: SecretBackend? = nil,
         defaults: UserDefaults = .standard) {
        self.backend = backend
        self.legacyBackend = legacyBackend
        self.defaults = defaults
    }

    func read(for key: String) -> String? {
        if case .value(let value) = readDetail(for: key) { return value }
        return nil
    }

    /// Keeps the legacy fallback semantics of `read(for:)`, but distinguishes an
    /// authorization failure so callers can log it and skip retries.
    private func readDetail(for key: String) -> KeychainReadDetail {
        let account = Self.legacyPrefix + key
        var keychainError: SecretStoreError?
        do {
            if let value = try backend.read(account: account) {
                // Active store is authoritative; drop any leftover plaintext copy.
                defaults.removeObject(forKey: account)
                return .value(value)
            }
        } catch let error as SecretStoreError {
            keychainError = error
            logger.error("读取密钥存储失败，检查旧存储：\(error.localizedDescription, privacy: .public)")
        } catch {
            logger.error("读取密钥存储失败，检查旧存储：\(error.localizedDescription, privacy: .public)")
        }

        guard let legacy = defaults.string(forKey: account) else {
            if let status = keychainError?.status, Self.isAuthorizationFailure(status) {
                return .authFailed(status)
            }
            return .value(nil)
        }
        if canPersistLegacyFallback {
            do {
                try backend.write(legacy, account: account)
                defaults.removeObject(forKey: account)
            } catch {
                logger.error("旧密钥迁移失败，保留旧存储：\(error.localizedDescription, privacy: .public)")
            }
        }
        return .value(legacy)
    }

    /// While the Keychain import is pending, legacy defaults must not create `secrets.json`
    /// early or the next launch would skip the import.
    private var canPersistLegacyFallback: Bool {
        guard let fileBackend = backend as? FileBackend, legacyBackend != nil else { return true }
        return fileBackend.fileExists
    }

    static func isAuthorizationFailure(_ status: OSStatus) -> Bool {
        status == errSecAuthFailed || status == errSecInteractionNotAllowed || status == errSecUserCanceled
    }

    /// Runs `read(for:)` off the caller's thread. `SecItemCopyMatching` can block
    /// forever when the login keychain is locked or its ACL prompt has no UI, so the
    /// caller gets `.timedOut` at the deadline instead of hanging. A timeout of zero
    /// skips the read entirely (fault injection for the degraded UI path).
    func read(for key: String, timeout: TimeInterval) async -> SecretReadOutcome {
        guard timeout > 0 else { return .timedOut }
        switch await Self.raceWithTimeout(timeout, { self.readDetail(for: key) }) {
        case .finished(let detail):
            switch detail {
            case .value(let value): return .value(value)
            case .authFailed(let status): return .authFailed(status)
            }
        case .timedOut: return .timedOut
        }
    }

    func save(_ value: String, for key: String) throws {
        let account = Self.legacyPrefix + key
        try backend.write(value, account: account)
        defaults.removeObject(forKey: account)
    }

    func delete(for key: String) throws {
        let account = Self.legacyPrefix + key
        // Always clear the plaintext copy, even when the backend delete fails.
        defaults.removeObject(forKey: account)
        try backend.delete(account: account)
    }

    /// Migrates every legacy `apikey_*` UserDefaults entry into the active store.
    /// Returns the account names that failed; their old values stay untouched.
    @discardableResult
    func migrateLegacyDefaults() -> [String] {
        let accounts = defaults.dictionaryRepresentation().keys.filter {
            $0.hasPrefix(Self.legacyPrefix)
        }
        var failures: [String] = []

        for account in accounts {
            guard let secret = defaults.string(forKey: account), !secret.isEmpty else {
                defaults.removeObject(forKey: account)
                continue
            }
            do {
                if try backend.read(account: account) == nil {
                    try backend.write(secret, account: account)
                }
                defaults.removeObject(forKey: account)
                logger.info("已迁移旧密钥：\(account, privacy: .public)")
            } catch {
                failures.append(account)
                logger.error("迁移旧密钥失败：\(account, privacy: .public)，\(error.localizedDescription, privacy: .public)")
            }
        }

        return failures
    }

    /// Background variant of `migrateLegacyDefaults()`. Returns nil when the backend
    /// did not answer in time; the legacy values stay in place for a later retry.
    func migrateLegacyDefaults(timeout: TimeInterval) async -> [String]? {
        guard timeout > 0 else { return nil }
        switch await Self.raceWithTimeout(timeout, { self.migrateLegacyDefaults() }) {
        case .finished(let failures): return failures
        case .timedOut: return nil
        }
    }

    /// One-time import of legacy Keychain items into `secrets.json`. Once the file exists
    /// the Keychain is never touched again; timed-out work keeps its thread blocked.
    func migrateFromKeychainIfNeeded(timeout: TimeInterval) async -> KeychainMigrationOutcome {
        guard timeout > 0 else { return .timedOut }
        switch await Self.raceWithTimeout(timeout, { self.migrateFromKeychain() }) {
        case .finished(let outcome): return outcome
        case .timedOut: return .timedOut
        }
    }

    private func migrateFromKeychain() -> KeychainMigrationOutcome {
        guard let fileBackend = backend as? FileBackend else { return .alreadyMigrated }
        guard !fileBackend.fileExists else {
            logger.notice("secret store=file")
            return .alreadyMigrated
        }
        guard let legacyBackend, let listing = legacyBackend as? SecretBackendListing else {
            return .alreadyMigrated
        }
        do {
            let accounts = try listing.accounts().filter { $0.hasPrefix(Self.legacyPrefix) }
            var values: [String: String] = [:]
            var failures: [String] = []
            for account in accounts {
                do {
                    if let value = try legacyBackend.read(account: account), !value.isEmpty {
                        values[account] = value
                    }
                } catch {
                    failures.append(account)
                    logger.error("迁移 Keychain 条目失败：\(account, privacy: .public)，\(error.localizedDescription, privacy: .public)")
                }
            }
            guard failures.isEmpty else { return .failed(failures) }
            try fileBackend.replaceAll(values)
            logger.notice("secret store=file migrated=\(values.count, privacy: .public)")
            return .migrated(values.count)
        } catch {
            logger.error("Keychain 迁移失败：\(error.localizedDescription, privacy: .public)")
            return .failed([])
        }
    }

    /// The work itself cannot be cancelled, so on timeout its thread stays blocked.
    private static func raceWithTimeout<Value>(
        _ seconds: TimeInterval,
        _ work: @escaping () -> Value
    ) async -> TimeoutResult<Value> {
        await withCheckedContinuation { (continuation: CheckedContinuation<TimeoutResult<Value>, Never>) in
            let gate = RaceGate()
            DispatchQueue.global(qos: .utility).async {
                let value = work()
                if gate.claim() { continuation.resume(returning: .finished(value)) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                if gate.claim() { continuation.resume(returning: .timedOut) }
            }
        }
    }
}

/// Best-effort CDHash of the running binary; used only to explain ACL aborts.
enum SigningIdentity {
    static func currentCDHash() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let info = information as? [String: Any],
              let hash = info[kSecCodeInfoUnique as String] as? Data else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}
