//
//  ProfileStore.swift
//  Claude Usage
//
//  Created by Claude Code on 2026-01-07.
//

import Foundation

/// Where ProfileStore keeps credential fields. The app uses `KeychainService`;
/// tests pass an in-memory store.
protocol ProfileSecretStorage: AnyObject {
    var profileSecretStorageKnownUnavailable: Bool { get }
    func saveProfileSecret(_ value: String?, profileId: UUID, field: KeychainService.ProfileSecretField) -> Bool
    func loadProfileSecret(profileId: UUID, field: KeychainService.ProfileSecretField) -> String?
    func verifyProfileSecret(_ expected: String, profileId: UUID, field: KeychainService.ProfileSecretField) -> Bool
    func deleteAllProfileSecrets(profileId: UUID)
}

extension KeychainService: ProfileSecretStorage {}

/// Manages storage and retrieval of profiles and profile-related data
class ProfileStore {
    static let shared = ProfileStore()

    private let defaults: UserDefaults
    private let keychainService: ProfileSecretStorage

    private enum Keys {
        static let profiles = "profiles_v3"
        static let profilesBackupPrefix = "profiles_v3_backup_"
        static let profilesUnreadablePrefix = "profiles_v3_unreadable_"
        static let activeProfileId = "activeProfileId"
        static let displayMode = "profileDisplayMode"
        static let multiProfileConfig = "multiProfileDisplayConfig"
    }

    /// One-time flag so the expected no-keychain-store situation on ad-hoc dev
    /// builds is logged once, not on every save cycle.
    private static var loggedNoKeychainStoreOnce = false

    /// The `profiles_v3` data this instance last read or wrote, and the entries in it
    /// that this build cannot decode. Saves put those entries back.
    private var lastStoredData: Data?
    private var undecodableEntries: [UndecodableEntry] = []

    /// The app uses the defaults; tests pass their own suite and secret storage.
    init(defaults: UserDefaults = .standard, secretStorage: ProfileSecretStorage = KeychainService.shared) {
        // Use standard UserDefaults (app container)
        self.defaults = defaults
        self.keychainService = secretStorage
        LoggingService.shared.log("ProfileStore: Using standard app container storage")
    }

    // MARK: - Profile Management

    func saveProfiles(_ profiles: [Profile]) {
        // Persist credential fields to the Keychain FIRST; the plist encoding below
        // excludes them (#267 / GHSA-mfxh-xpwm-23c7 — the plist is cleartext on disk).
        var allSecretsInKeychain = true
        for profile in profiles {
            allSecretsInKeychain = persistSecrets(of: profile) && allSecretsInKeychain
        }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted // For debugging
            if !allSecretsInKeychain {
                // Zero-data-loss fallback: if any Keychain write failed, keep the
                // credentials in the plist for this save so nothing is lost; the
                // migration retries on the next save.
                encoder.userInfo[Profile.includeSecretsKey] = true
                if keychainService.profileSecretStorageKnownUnavailable {
                    // Expected on ad-hoc dev builds — not an error, and saves run
                    // on every refresh, so say it once instead of every cycle.
                    if !Self.loggedNoKeychainStoreOnce {
                        Self.loggedNoKeychainStoreOnce = true
                        LoggingService.shared.log("ProfileStore: no reachable keychain store in this build — credentials remain in plist (expected for ad-hoc dev builds)")
                    }
                } else {
                    LoggingService.shared.logError("ProfileStore: Keychain write failed — keeping credentials in plist for this save (will retry)")
                }
            }
            var data = try encoder.encode(profiles)
            let keptEntries = movingSecretsToKeychain(entriesToKeepOnSave(), savedIds: Set(profiles.map(\.id)))
            if !keptEntries.isEmpty {
                data = try Self.splice(keptEntries, into: data)
            }
            defaults.set(data, forKey: Keys.profiles)
            lastStoredData = data
            undecodableEntries = keptEntries

            // Verify save
            if let savedData = defaults.data(forKey: Keys.profiles) {
                LoggingService.shared.log("ProfileStore: Saved \(profiles.count) profiles (\(savedData.count) bytes)")
            } else {
                LoggingService.shared.logError("ProfileStore: Failed to verify save!")
            }
        } catch {
            LoggingService.shared.logStorageError("saveProfiles", error: error)
        }
    }

    /// Returns every stored profile this build can decode. An empty result can mean
    /// that nothing is stored, or that what is stored cannot be read. Callers may save
    /// a new default profile in both cases, because `saveProfiles` never overwrites
    /// entries or data that could not be read.
    func loadProfiles() -> [Profile] {
        guard let stored = defaults.object(forKey: Keys.profiles) else {
            LoggingService.shared.log("ProfileStore: No profiles found in storage")
            return []
        }

        do {
            guard let data = stored as? Data else { throw CocoaError(.coderReadCorrupt) }
            // One by one: a profile that fails to decode must not take the others with it.
            let decoded = try Self.decodeLossy(data)
            var profiles = decoded.profiles
            // Loads are frequent, so log only when the entries change.
            if !decoded.failed.isEmpty, decoded.failed != undecodableEntries {
                LoggingService.shared.logError("ProfileStore: \(decoded.failed.count) stored profile(s) could not be decoded (positions \(decoded.failed.map(\.index))); keeping them in storage")
            }
            lastStoredData = data
            undecodableEntries = decoded.failed

            // Hydrate credential fields from the Keychain. A value still present in
            // the plist wins (it is either pre-migration, or was written by an older
            // app version more recently than our Keychain copy) and gets migrated on
            // the save below.
            var plistHadSecrets = false
            for i in profiles.indices {
                let id = profiles[i].id
                if profiles[i].claudeSessionKey != nil {
                    plistHadSecrets = true
                } else {
                    profiles[i].claudeSessionKey = keychainService.loadProfileSecret(profileId: id, field: .claudeSessionKey)
                }
                if profiles[i].apiSessionKey != nil {
                    plistHadSecrets = true
                } else {
                    profiles[i].apiSessionKey = keychainService.loadProfileSecret(profileId: id, field: .apiSessionKey)
                }
                if profiles[i].cliCredentialsJSON != nil {
                    plistHadSecrets = true
                } else {
                    profiles[i].cliCredentialsJSON = keychainService.loadProfileSecret(profileId: id, field: .cliCredentialsJSON)
                }
                if profiles[i].codexCredentialsJSON != nil {
                    plistHadSecrets = true
                } else {
                    profiles[i].codexCredentialsJSON = keychainService.loadProfileSecret(profileId: id, field: .codexCredentialsJSON)
                }
            }

            if plistHadSecrets {
                LoggingService.shared.log("ProfileStore: migrating plaintext credentials from plist to Keychain (#267)")
                saveProfiles(profiles)  // writes Keychain + scrubbed plist (or keeps plist on failure)
            }

            LoggingService.shared.log("ProfileStore: Loaded \(profiles.count) profiles from storage")
            return profiles
        } catch {
            LoggingService.shared.logError("ProfileStore: Stored profiles are not a JSON array; the next save sets them aside")
            return []
        }
    }

    // MARK: - Unreadable Data

    /// The undecodable entries in `profiles_v3` right now. Data that is not a JSON array
    /// is copied to another key first, because the caller is about to replace it.
    ///
    /// Storage is parsed only when it differs from what this instance last read or wrote
    /// (another instance or a migration wrote it, or nothing was loaded before this save),
    /// so an ordinary save costs one comparison.
    private func entriesToKeepOnSave() -> [UndecodableEntry] {
        guard let stored = defaults.object(forKey: Keys.profiles) else { return [] }
        if let data = stored as? Data {
            if data == lastStoredData { return undecodableEntries }
            if let decoded = try? Self.decodeLossy(data) { return decoded.failed }
        }
        setAsideUnreadableProfiles(stored)
        return []
    }

    /// Moves credentials that an undecodable entry still has in cleartext to the Keychain,
    /// as a save does for the profiles that decode. A build that can read the entry finds
    /// them there. A value stays in the entry if its Keychain write fails, if the entry has
    /// no profile ID, or if a saved profile has the same ID and owns those Keychain items.
    private func movingSecretsToKeychain(_ entries: [UndecodableEntry], savedIds: Set<UUID>) -> [UndecodableEntry] {
        guard !keychainService.profileSecretStorageKnownUnavailable else { return entries }
        return entries.map { entry in
            guard var object = (try? JSONSerialization.jsonObject(with: entry.raw)) as? [String: Any],
                  let id = (object["id"] as? String).flatMap(UUID.init(uuidString:)),
                  !savedIds.contains(id) else { return entry }
            var moved = false
            for (key, field) in Self.secretFields {
                guard let value = object[key] as? String, persistSecret(value, id, field) else { continue }
                object[key] = nil
                moved = true
            }
            guard moved, let raw = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return entry }
            return UndecodableEntry(index: entry.index, raw: raw)
        }
    }

    /// Copies unreadable profile data to `profiles_v3_unreadable_<timestamp>` and keeps the
    /// newest two copies. Credential values are replaced: the data can hold some in cleartext
    /// (a build without a Keychain, or a failed Keychain write), and nothing would ever
    /// remove them from the copy.
    private func setAsideUnreadableProfiles(_ stored: Any) {
        var timestamp = Int(Date().timeIntervalSince1970)
        while defaults.object(forKey: Keys.profilesUnreadablePrefix + String(timestamp)) != nil {
            timestamp += 1
        }
        let key = Keys.profilesUnreadablePrefix + String(timestamp)
        switch stored {
        case let data as Data:
            defaults.set(Self.redactingSecrets(in: data), forKey: key)
        case let text as String:
            defaults.set(String(decoding: Self.redactingSecrets(in: Data(text.utf8)), as: UTF8.self), forKey: key)
        default:
            // No version of the app stored another type, so there is nothing to recover.
            LoggingService.shared.logError("ProfileStore: Stored profiles had an unexpected type and were replaced")
            return
        }
        let copies = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(Keys.profilesUnreadablePrefix) }
            .sorted(by: >)
        copies.dropFirst(2).forEach { defaults.removeObject(forKey: $0) }
        LoggingService.shared.logError("ProfileStore: Unreadable profiles copied to \(key), without credentials")
    }

    // MARK: - Backup

    /// Identifies the running build for `backUpProfilesIfNeeded`. The version and build
    /// number stay the same between releases while installs from `main` go on, so the
    /// executable's modification date (its build time) is part of it.
    static var currentBuildIdentifier: String {
        let info = Bundle.main.infoDictionary
        var parts = ["CFBundleShortVersionString", "CFBundleVersion"].map { info?[$0] as? String ?? "0" }
        if let date = try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            parts.append(String(Int(date.timeIntervalSince1970)))
        }
        return parts.joined(separator: "-")
    }

    /// Copies `profiles_v3`, without credentials, to `profiles_v3_backup_<build>` once per
    /// build and keeps the newest `keep` copies. Call it before the build first saves.
    /// Data that is not a JSON array is skipped, because its credentials cannot be removed.
    func backUpProfilesIfNeeded(build: String = ProfileStore.currentBuildIdentifier, keep: Int = 2, now: Date = Date()) {
        let key = Keys.profilesBackupPrefix + build
        guard defaults.object(forKey: key) == nil,
              let data = defaults.data(forKey: Keys.profiles),
              let stripped = Self.strippedOfSecrets(data) else { return }
        defaults.set(stripped, forKey: key)
        defaults.set(now, forKey: key + ".date")

        func date(of backup: String) -> Date {
            defaults.object(forKey: backup + ".date") as? Date ?? .distantPast
        }
        let backups = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(Keys.profilesBackupPrefix) && !$0.hasSuffix(".date") }
            .sorted { date(of: $0) > date(of: $1) }
        for old in backups.dropFirst(keep) {
            defaults.removeObject(forKey: old)
            defaults.removeObject(forKey: old + ".date")
        }
        LoggingService.shared.log("ProfileStore: Backed up profiles without credentials for build \(build)")
    }

    // MARK: - Secrets

    /// Writes a profile's credential fields to the Keychain (nil deletes the item so a
    /// signed-out credential can't be resurrected). Returns false if any write failed.
    /// Every non-nil write is READ BACK and byte-compared before we trust it — the
    /// plist copy is only ever scrubbed for values proven to be retrievable.
    private func persistSecrets(of profile: Profile) -> Bool {
        var ok = true
        ok = persistSecret(profile.claudeSessionKey, profile.id, .claudeSessionKey) && ok
        ok = persistSecret(profile.apiSessionKey, profile.id, .apiSessionKey) && ok
        ok = persistSecret(profile.cliCredentialsJSON, profile.id, .cliCredentialsJSON) && ok
        ok = persistSecret(profile.codexCredentialsJSON, profile.id, .codexCredentialsJSON) && ok
        return ok
    }

    private func persistSecret(_ value: String?, _ profileId: UUID, _ field: KeychainService.ProfileSecretField) -> Bool {
        guard keychainService.saveProfileSecret(value, profileId: profileId, field: field) else {
            return false
        }
        guard let value = value else { return true }  // deletions need no read-back
        return keychainService.verifyProfileSecret(value, profileId: profileId, field: field)
    }

    /// Removes a deleted profile's Keychain items.
    func deleteProfileSecrets(_ profileId: UUID) {
        keychainService.deleteAllProfileSecrets(profileId: profileId)
    }

    func saveActiveProfileId(_ id: UUID) {
        defaults.set(id.uuidString, forKey: Keys.activeProfileId)
    }

    func loadActiveProfileId() -> UUID? {
        guard let uuidString = defaults.string(forKey: Keys.activeProfileId) else {
            return nil
        }
        return UUID(uuidString: uuidString)
    }

    func saveDisplayMode(_ mode: ProfileDisplayMode) {
        defaults.set(mode.rawValue, forKey: Keys.displayMode)
    }

    func loadDisplayMode() -> ProfileDisplayMode {
        guard let rawValue = defaults.string(forKey: Keys.displayMode),
              let mode = ProfileDisplayMode(rawValue: rawValue) else {
            return .single
        }
        return mode
    }

    // MARK: - Multi-Profile Display Config

    func saveMultiProfileConfig(_ config: MultiProfileDisplayConfig) {
        do {
            let data = try JSONEncoder().encode(config)
            defaults.set(data, forKey: Keys.multiProfileConfig)
        } catch {
            LoggingService.shared.logStorageError("saveMultiProfileConfig", error: error)
        }
    }

    func loadMultiProfileConfig() -> MultiProfileDisplayConfig {
        guard let data = defaults.data(forKey: Keys.multiProfileConfig) else {
            return .default
        }
        do {
            return try JSONDecoder().decode(MultiProfileDisplayConfig.self, from: data)
        } catch {
            LoggingService.shared.logStorageError("loadMultiProfileConfig", error: error)
            return .default
        }
    }

    // MARK: - Credential Helpers

    func saveProfileCredentials(_ profileId: UUID, credentials: ProfileCredentials) throws {
        var profiles = loadProfiles()
        guard let index = profiles.firstIndex(where: { $0.id == profileId }) else {
            throw NSError(domain: "ProfileStore", code: 404, userInfo: [NSLocalizedDescriptionKey: "Profile not found"])
        }

        // Update credentials directly in profile
        profiles[index].claudeSessionKey = credentials.claudeSessionKey
        profiles[index].organizationId = credentials.organizationId
        profiles[index].apiSessionKey = credentials.apiSessionKey
        profiles[index].apiOrganizationId = credentials.apiOrganizationId
        profiles[index].cliCredentialsJSON = credentials.cliCredentialsJSON

        saveProfiles(profiles)
    }

    func loadProfileCredentials(_ profileId: UUID) throws -> ProfileCredentials {
        let profiles = loadProfiles()
        guard let profile = profiles.first(where: { $0.id == profileId }) else {
            throw NSError(domain: "ProfileStore", code: 404, userInfo: [NSLocalizedDescriptionKey: "Profile not found"])
        }

        return ProfileCredentials(
            claudeSessionKey: profile.claudeSessionKey,
            organizationId: profile.organizationId,
            apiSessionKey: profile.apiSessionKey,
            apiOrganizationId: profile.apiOrganizationId,
            cliCredentialsJSON: profile.cliCredentialsJSON
        )
    }
}
