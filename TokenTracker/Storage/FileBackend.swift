import Darwin
import Foundation
import os

/// Plaintext secret file at `~/Library/Application Support/TokenTracker/secrets.json`.
/// Directory is 0700 and file is 0600; writes replace the file atomically via a temp file + rename.
struct FileBackend: SecretBackend {
    static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TokenTracker", isDirectory: true)
            .appendingPathComponent("secrets.json")
    }

    let fileURL: URL
    /// Test seam run after the temp file is ready and before the atomic rename.
    var beforeReplace: (() throws -> Void)?
    private let logger = Logger(subsystem: "com.tokentracker", category: "SecretStore")

    init(fileURL: URL = FileBackend.defaultFileURL) {
        self.fileURL = fileURL
    }

    var fileExists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    func read(account: String) throws -> String? {
        try load()[account]
    }

    func write(_ value: String, account: String) throws {
        var values = try load()
        values[account] = value
        try save(values)
    }

    func delete(account: String) throws {
        var values = try load()
        guard values.removeValue(forKey: account) != nil else { return }
        try save(values)
    }

    /// Replaces the whole store in one atomic write; used by the Keychain import.
    func replaceAll(_ values: [String: String]) throws {
        try save(values)
    }

    /// Missing, empty or malformed JSON reads as an empty store so a bad file never blocks recovery.
    private func load() throws -> [String: String] {
        guard fileExists else { return [:] }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw FileSecretError(operation: "读取", reason: error.localizedDescription)
        }
        guard !data.isEmpty else { return [:] }
        guard let values = try? JSONDecoder().decode([String: String].self, from: data) else {
            logger.error("secrets.json 损坏，按空存储处理")
            return [:]
        }
        return values
    }

    private func save(_ values: [String: String]) throws {
        let directory = fileURL.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".secrets.json.\(UUID().uuidString).tmp")
        var tempCreated = false
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let data = try JSONEncoder().encode(values)
            guard FileManager.default.createFile(atPath: tempURL.path, contents: data,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw FileSecretError(operation: "写入", reason: "无法创建临时文件")
            }
            tempCreated = true
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            try beforeReplace?()
            guard rename(tempURL.path, fileURL.path) == 0 else {
                throw FileSecretError(operation: "写入", reason: "rename 失败（errno \(errno)）")
            }
            tempCreated = false
        } catch {
            if tempCreated { try? FileManager.default.removeItem(at: tempURL) }
            if let fileError = error as? FileSecretError { throw fileError }
            throw FileSecretError(operation: "写入", reason: error.localizedDescription)
        }
    }
}

/// File storage failure; never carries secret values.
struct FileSecretError: LocalizedError {
    let operation: String
    let reason: String

    var errorDescription: String? {
        "本机密钥文件\(operation)失败：\(reason)"
    }
}
