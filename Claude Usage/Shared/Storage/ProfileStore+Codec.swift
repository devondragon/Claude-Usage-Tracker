//
//  ProfileStore+Codec.swift
//  Claude Usage
//
//  JSON helpers behind ProfileStore's loading, saving and backups. Static, so
//  tests can call them without UserDefaults.
//

import Foundation

extension ProfileStore {
    /// A stored array entry this build cannot decode, kept as raw JSON.
    struct UndecodableEntry: Equatable {
        /// Position in the stored array.
        let index: Int
        let raw: Data
    }

    // MARK: - Decoding one by one

    /// Splits the stored array into the profiles that decode and the raw JSON of
    /// the entries that do not. Throws only when `data` is not a JSON array.
    static func decodeLossy(_ data: Data) throws -> (profiles: [Profile], failed: [UndecodableEntry]) {
        let decoder = JSONDecoder()
        // Loads are frequent and nearly always clean, so try the whole array first.
        if let profiles = try? decoder.decode([Profile].self, from: data) {
            return (profiles, [])
        }

        guard let array = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        var profiles: [Profile] = []
        var failed: [UndecodableEntry] = []
        for (index, element) in array.enumerated() {
            let raw = try JSONSerialization.data(withJSONObject: element, options: [.fragmentsAllowed, .sortedKeys])
            if let profile = try? decoder.decode(Profile.self, from: raw) {
                profiles.append(profile)
            } else {
                failed.append(UndecodableEntry(index: index, raw: raw))
            }
        }
        return (profiles, failed)
    }

    /// Puts raw entries back at their stored positions in an encoded `[Profile]`
    /// array. A position past the end (profiles were deleted) becomes the end.
    static func splice(_ entries: [UndecodableEntry], into encoded: Data) throws -> Data {
        guard var array = try JSONSerialization.jsonObject(with: encoded) as? [Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        for entry in entries.sorted(by: { $0.index < $1.index }) {
            let value = try JSONSerialization.jsonObject(with: entry.raw, options: [.fragmentsAllowed])
            array.insert(value, at: min(entry.index, array.count))
        }
        return try JSONSerialization.data(withJSONObject: array, options: [.prettyPrinted])
    }

    // MARK: - Credentials in stored data

    /// The JSON key of each credential field and where it belongs in the Keychain. They
    /// match the fields `Profile` encodes only with `includeSecretsKey` (a test checks this).
    static let secretFields: [String: KeychainService.ProfileSecretField] = [
        "claudeSessionKey": .claudeSessionKey,
        "apiSessionKey": .apiSessionKey,
        "cliCredentialsJSON": .cliCredentialsJSON,
        "codexCredentialsJSON": .codexCredentialsJSON
    ]

    /// Credential fields that must never be copied into a backup.
    static var secretFieldKeys: Set<String> { Set(secretFields.keys) }

    /// Returns `data` with the value of every credential field replaced, for data that
    /// does not parse as JSON. Works on bytes (Latin-1 maps each byte to one character),
    /// so everything else stays as it was. Also covers a value cut off at the end.
    static func redactingSecrets(in data: Data) -> Data {
        guard let text = String(data: data, encoding: .isoLatin1) else { return Data() }
        let keys = secretFieldKeys.sorted().joined(separator: "|")
        let redacted = text.replacingOccurrences(
            of: #"("(?:\#(keys))"\s*:\s*")[^"\\]*+(?:\\[\s\S][^"\\]*+)*+"#,
            with: "$1REDACTED",
            options: .regularExpression
        )
        return redacted.data(using: .isoLatin1) ?? Data()
    }

    // MARK: - Backup

    /// Returns `data` with every credential field removed at any depth, or nil if
    /// it is not a JSON array.
    static func strippedOfSecrets(_ data: Data) -> Data? {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        return try? JSONSerialization.data(withJSONObject: removingSecrets(from: array), options: [.prettyPrinted])
    }

    private static func removingSecrets(from value: Any) -> Any {
        if let object = value as? [String: Any] {
            return object
                .filter { !secretFieldKeys.contains($0.key) }
                .mapValues { removingSecrets(from: $0) }
        }
        if let array = value as? [Any] {
            return array.map { removingSecrets(from: $0) }
        }
        return value
    }
}
