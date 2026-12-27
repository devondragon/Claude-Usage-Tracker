//
//  CodexHome.swift
//  Claude Usage
//
//  One Codex folder (`CODEX_HOME`). Codex keeps one login per folder, either in
//  `auth.json` or in the login keychain, depending on `cli_auth_credentials_store`
//  in the folder's `config.toml`.
//

import CryptoKit
import Foundation
import Security

nonisolated struct CodexHome: Hashable, Identifiable, Sendable {
    /// Canonical path. Codex hashes this exact form for its keychain account, and
    /// it makes a symlinked folder equal to its target.
    let path: String

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var authFileURL: URL { url.appendingPathComponent("auth.json") }
    var configURL: URL { url.appendingPathComponent("config.toml") }
    var displayPath: String { (path as NSString).abbreviatingWithTildeInPath }

    init(url: URL) {
        path = Self.canonicalPath(url.path)
    }

    // MARK: - Lookup

    /// `$CODEX_HOME` when set and non-empty, otherwise `~/.codex`.
    static func defaultHome(env: [String: String] = ProcessInfo.processInfo.environment) -> CodexHome {
        if let value = env["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            return CodexHome(url: URL(fileURLWithPath: (value as NSString).expandingTildeInPath))
        }
        return CodexHome(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"))
    }

    /// The folder a profile tracks: its own choice, or the default.
    @MainActor
    static func home(for profile: Profile) -> CodexHome {
        profile.codexHomePath.map { CodexHome(url: URL(fileURLWithPath: $0)) } ?? defaultHome()
    }

    /// `.codex` and `.codex-*` folders in `directory` that Codex has used, sorted by
    /// path, followed by any `including` folders that were not found that way.
    static func discover(
        in directory: URL = FileManager.default.homeDirectoryForCurrentUser,
        including extra: [CodexHome] = []
    ) -> [CodexHome] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var homes: [CodexHome] = []
        for name in names.sorted() where name == ".codex" || name.hasPrefix(".codex-") {
            let home = CodexHome(url: directory.appendingPathComponent(name))
            let isUsed = [home.configURL, home.authFileURL].contains {
                FileManager.default.fileExists(atPath: $0.path)
            }
            if isUsed, !homes.contains(home) { homes.append(home) }
        }
        for home in extra where !homes.contains(home) { homes.append(home) }
        return homes
    }

    // MARK: - Login

    /// Whether this folder's login is the `auth.json` file. A file left behind in a
    /// folder set to `keyring` is stale, so it does not count.
    var usesAuthFile: Bool {
        guard FileManager.default.fileExists(atPath: authFileURL.path) else { return false }
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        return Self.configValue("cli_auth_credentials_store", in: config) != "keyring"
    }

    /// Whether a login exists here. Never shows a keychain prompt.
    var hasLogin: Bool { usesAuthFile || hasKeychainLogin }

    /// Account of Codex's `Codex Auth` keychain item for this folder
    /// (`compute_store_key` in codex-rs/login/src/auth/storage.rs).
    var keychainAccount: String {
        let hex = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return "cli|\(hex.prefix(16))"
    }

    /// Attribute lookup only. Asking for the item's data would show a password
    /// prompt, because its access list trusts only the `codex` binary.
    private var hasKeychainLogin: Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Codex Auth",
            kSecAttrAccount as String: keychainAccount,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    // MARK: - config.toml

    /// Minimal TOML line scan for `key = "..."` (comments and quotes handled; a
    /// full TOML parser is overkill for the two keys the app reads).
    static func configValue(_ key: String, in contents: String) -> String? {
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            // omittingEmptySubsequences must stay FALSE: a fully commented-out
            // line ("# key = ...") splits to ["", " key..."], and dropping the
            // leading empty piece would resurrect the comment as the active setting.
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
            let trimmed = line?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespacesAndNewlines) == key else { continue }
            var value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    // MARK: - Helpers

    /// `realpath`, as Codex uses. `URL.resolvingSymlinksInPath` strips `/private`
    /// and would hash to a different keychain account. A missing folder keeps its path.
    private static func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

extension Profile {
    /// A copy that tracks `home`. The saved usage belongs to the old folder's account,
    /// so it is dropped when the folder changes.
    func selectingCodexHome(_ home: CodexHome) -> Profile {
        var copy = self
        copy.codexHomePath = home.path
        if !copy.hasSameUsageSource(as: self) { copy.claudeUsage = nil }
        return copy
    }
}
