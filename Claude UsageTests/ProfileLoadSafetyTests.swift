import XCTest
@testable import Claude_Usage

/// Stands in for the Keychain. `isAvailable = false` behaves like an ad-hoc build,
/// where credentials stay in the plist.
@MainActor
private final class InMemorySecretStorage: ProfileSecretStorage {
    var isAvailable = true
    private(set) var secrets: [String: String] = [:]

    var profileSecretStorageKnownUnavailable: Bool { !isAvailable }

    private func key(_ profileId: UUID, _ field: KeychainService.ProfileSecretField) -> String {
        "\(profileId).\(field.rawValue)"
    }

    func saveProfileSecret(_ value: String?, profileId: UUID, field: KeychainService.ProfileSecretField) -> Bool {
        guard isAvailable || value == nil else { return false }
        secrets[key(profileId, field)] = value
        return true
    }

    func loadProfileSecret(profileId: UUID, field: KeychainService.ProfileSecretField) -> String? {
        secrets[key(profileId, field)]
    }

    func verifyProfileSecret(_ expected: String, profileId: UUID, field: KeychainService.ProfileSecretField) -> Bool {
        secrets[key(profileId, field)] == expected
    }

    func deleteAllProfileSecrets(profileId: UUID) {
        for field in KeychainService.ProfileSecretField.allCases {
            secrets[key(profileId, field)] = nil
        }
    }
}

/// One profile that cannot be decoded, or data that cannot be read at all, must never
/// cost the user their stored profiles. Everything runs on a throwaway UserDefaults
/// suite and an in-memory secret store.
@MainActor
final class ProfileLoadSafetyTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    /// Deallocating a main-actor class created in a test crashes on macOS 15
    /// (isolated deinit back-deployment), so keep them alive for the whole run.
    private static var retained: [AnyObject] = []

    override func setUp() {
        super.setUp()
        suiteName = "ProfileLoadSafetyTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeStore(secretsAvailable: Bool = true) -> ProfileStore {
        let secrets = InMemorySecretStorage()
        secrets.isAvailable = secretsAvailable
        return makeStore(secrets)
    }

    private func makeStore(_ secrets: InMemorySecretStorage) -> ProfileStore {
        let store = ProfileStore(defaults: defaults, secretStorage: secrets)
        Self.retained += [secrets, store]
        return store
    }

    private func makeManager(_ store: ProfileStore) -> ProfileManager {
        let manager = ProfileManager(profileStore: store, syncsLoginToDefaultProfile: false)
        Self.retained.append(manager)
        return manager
    }

    private static func badEntry(_ name: String) -> [String: Any] {
        ["id": UUID().uuidString, "name": name, "refreshInterval": "fast", "newerField": ["kept": true]]
    }

    /// Stores encoded profiles with undecodable entries inserted at the given positions.
    private func storeProfiles(_ names: [String], bad: [(name: String, index: Int)]) throws {
        let encoded = try JSONEncoder().encode(names.map { Profile(name: $0) })
        var array = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [Any])
        for entry in bad {
            array.insert(Self.badEntry(entry.name), at: entry.index)
        }
        defaults.set(try JSONSerialization.data(withJSONObject: array), forKey: "profiles_v3")
    }

    private func storedEntries() throws -> [[String: Any]] {
        let data = try XCTUnwrap(defaults.data(forKey: "profiles_v3"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func storedNames() throws -> [String] {
        try storedEntries().map { $0["name"] as? String ?? "?" }
    }

    private func keys(_ prefix: String) -> [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) && !$0.hasSuffix(".date") }
    }

    // MARK: - Decoding and splicing

    func testDecodeLossyKeepsGoodProfilesAndReportsBadPosition() throws {
        try storeProfiles(["A", "B"], bad: [("Bad", 1)])
        let result = try ProfileStore.decodeLossy(XCTUnwrap(defaults.data(forKey: "profiles_v3")))
        XCTAssertEqual(result.profiles.map(\.name), ["A", "B"])
        XCTAssertEqual(result.failed.map(\.index), [1])
    }

    func testDecodeLossyKeepsEntriesThatAreNotObjects() throws {
        let result = try ProfileStore.decodeLossy(Data(#"["text", 7, null, [1]]"#.utf8))
        XCTAssertTrue(result.profiles.isEmpty)
        let spliced = try ProfileStore.splice(result.failed, into: Data("[]".utf8))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: spliced) as? NSArray, ["text", 7, NSNull(), [1]] as NSArray)
    }

    func testDecodeLossyThrowsForDataThatIsNotAnArray() {
        for text in [#"{"not":"an array"}"#, "garbage", "null", ""] {
            XCTAssertThrowsError(try ProfileStore.decodeLossy(Data(text.utf8)), text)
        }
    }

    // MARK: - One bad entry among good ones

    func testBadEntrySurvivesLoadSaveAndReload() throws {
        try storeProfiles(["A", "B"], bad: [("Bad", 1)])
        let store = makeStore()

        var profiles = store.loadProfiles()
        XCTAssertEqual(profiles.map(\.name), ["A", "B"])
        profiles[0].name = "A2"
        store.saveProfiles(profiles)
        store.saveProfiles(profiles)

        XCTAssertEqual(try storedNames(), ["A2", "Bad", "B"])
        let bad = try storedEntries()[1]
        XCTAssertEqual(bad["refreshInterval"] as? String, "fast")
        XCTAssertEqual(bad["newerField"] as? [String: Bool], ["kept": true])
        XCTAssertEqual(makeStore().loadProfiles().map(\.name), ["A2", "B"])
    }

    func testBadEntriesKeepTheirPlaceWhenProfilesAreDeletedAndAdded() throws {
        try storeProfiles(["A", "B", "C"], bad: [("Bad1", 1), ("Bad2", 4)])
        XCTAssertEqual(try storedNames(), ["A", "Bad1", "B", "C", "Bad2"])
        let store = makeStore()

        var profiles = store.loadProfiles()
        profiles.removeAll { $0.name != "C" }
        store.saveProfiles(profiles)
        XCTAssertEqual(try storedNames(), ["C", "Bad1", "Bad2"])

        profiles = store.loadProfiles()
        profiles += [Profile(name: "D"), Profile(name: "E")]
        store.saveProfiles(profiles)
        XCTAssertEqual(try storedNames().filter { $0.hasPrefix("Bad") }, ["Bad1", "Bad2"])
        XCTAssertEqual(store.loadProfiles().map(\.name), ["C", "D", "E"])
    }

    func testSaveFromAStoreThatNeverLoadedKeepsBadEntry() throws {
        try storeProfiles(["A"], bad: [("Bad", 0)])
        makeStore().saveProfiles([Profile(name: "New")])
        XCTAssertEqual(try storedNames(), ["Bad", "New"])
    }

    func testStoreSeesBadEntriesWrittenAfterItsLoad() throws {
        try storeProfiles(["A"], bad: [])
        let store = makeStore()
        let profiles = store.loadProfiles()

        try storeProfiles(["A"], bad: [("Bad", 1)])
        store.saveProfiles(profiles)
        XCTAssertEqual(try storedNames(), ["A", "Bad"])

        // Removed from storage by something else: this store must not bring it back.
        try storeProfiles(["A"], bad: [])
        store.saveProfiles(profiles)
        XCTAssertEqual(try storedNames(), ["A"])
        defaults.removeObject(forKey: "profiles_v3")
        store.saveProfiles(profiles)
        XCTAssertEqual(try storedNames(), ["A"])
    }

    func testCredentialUpdateKeepsBadEntry() throws {
        try storeProfiles(["A"], bad: [("Bad", 0)])
        let store = makeStore()
        let id = try XCTUnwrap(store.loadProfiles().first?.id)
        try store.saveProfileCredentials(id, credentials: ProfileCredentials(claudeSessionKey: "sk-test"))

        XCTAssertEqual(try storedNames(), ["Bad", "A"])
        XCTAssertEqual(store.loadProfiles().first?.claudeSessionKey, "sk-test")
        XCTAssertNil(try storedEntries()[1]["claudeSessionKey"])
    }

    /// Loading credentials that are still in the plist saves from inside `loadProfiles`.
    func testCredentialMigrationDuringLoadKeepsBadEntry() throws {
        let json = #"[{"name":"Bad"},{"id":"11111111-2222-3333-4444-555555555555","name":"A","claudeSessionKey":"sk-test"}]"#
        defaults.set(Data(json.utf8), forKey: "profiles_v3")
        XCTAssertEqual(makeStore().loadProfiles().first?.claudeSessionKey, "sk-test")
        XCTAssertEqual(try storedNames(), ["Bad", "A"])
        XCTAssertNil(try storedEntries()[1]["claudeSessionKey"])
    }

    // MARK: - ProfileManager

    func testFirstLaunchCreatesDefaultProfile() throws {
        let manager = makeManager(makeStore())
        manager.loadProfiles()

        XCTAssertEqual(manager.profiles.count, 1)
        XCTAssertEqual(manager.activeProfile?.id, manager.profiles.first?.id)
        XCTAssertEqual(try storedNames(), manager.profiles.map(\.name))
        XCTAssertTrue(keys("profiles_v3_").isEmpty)
    }

    func testManagerKeepsGoodProfilesNextToABadOne() throws {
        try storeProfiles(["A", "B"], bad: [("Bad", 0)])
        let manager = makeManager(makeStore())
        manager.loadProfiles()
        XCTAssertEqual(manager.profiles.map(\.name), ["A", "B"])

        _ = manager.createProfile(name: "C")
        XCTAssertEqual(try storedNames(), ["Bad", "A", "B", "C"])
    }

    func testManagerAddsDefaultProfileWhenEveryEntryIsBad() throws {
        try storeProfiles([], bad: [("Bad1", 0), ("Bad2", 1)])
        let manager = makeManager(makeStore())
        manager.loadProfiles()

        XCTAssertEqual(manager.profiles.count, 1)
        XCTAssertEqual(try storedNames(), ["Bad1", "Bad2", manager.profiles[0].name])
    }

    func testManagerSetsGarbageAsideOnce() throws {
        let garbage = Data("garbage".utf8)
        defaults.set(garbage, forKey: "profiles_v3")
        let manager = makeManager(makeStore())
        manager.loadProfiles()
        _ = manager.createProfile(name: "New")

        let aside = keys("profiles_v3_unreadable_")
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(defaults.data(forKey: aside[0]), garbage)
        XCTAssertEqual(try storedNames(), manager.profiles.map(\.name))
        XCTAssertTrue(keys("profiles_v3_backup_").isEmpty, "unparsable data may hold credentials")
    }

    func testStoredValueThatIsNotDataIsSetAside() throws {
        defaults.set("not data", forKey: "profiles_v3")
        let store = makeStore()
        XCTAssertTrue(store.loadProfiles().isEmpty)
        store.saveProfiles([Profile(name: "New")])
        XCTAssertEqual(keys("profiles_v3_unreadable_").map { defaults.string(forKey: $0) }, ["not data"])
    }

    func testSettingAsideTwiceKeepsBothCopies() {
        let store = makeStore()
        for text in ["one", "two"] {
            defaults.set(Data(text.utf8), forKey: "profiles_v3")
            store.saveProfiles([Profile(name: "New")])
        }
        let copies = keys("profiles_v3_unreadable_").compactMap { defaults.data(forKey: $0) }
        XCTAssertEqual(Set(copies), [Data("one".utf8), Data("two".utf8)])
    }

    func testOnlyTheNewestTwoSetAsideCopiesAreKept() {
        let store = makeStore()
        for text in ["one", "two", "three"] {
            defaults.set(Data(text.utf8), forKey: "profiles_v3")
            store.saveProfiles([Profile(name: "New")])
        }
        let copies = keys("profiles_v3_unreadable_").compactMap { defaults.data(forKey: $0) }
        XCTAssertEqual(Set(copies), [Data("two".utf8), Data("three".utf8)])
    }

    // MARK: - Credentials in data that cannot be decoded

    func testCredentialsOfABadEntryMoveToTheKeychain() throws {
        let id = UUID()
        let json = #"[{"id":"\#(id)","name":"Bad","refreshInterval":"fast","claudeSessionKey":"SECRET1","cliCredentialsJSON":"SECRET2"}]"#
        defaults.set(Data(json.utf8), forKey: "profiles_v3")
        let secrets = InMemorySecretStorage()
        let store = makeStore(secrets)
        _ = store.loadProfiles()
        store.saveProfiles([Profile(name: "New")])

        XCTAssertEqual(try storedNames(), ["Bad", "New"])
        XCTAssertEqual(try storedEntries()[0]["refreshInterval"] as? String, "fast")
        let stored = String(decoding: try XCTUnwrap(defaults.data(forKey: "profiles_v3")), as: UTF8.self)
        XCTAssertFalse(stored.contains("SECRET"))
        XCTAssertEqual(secrets.loadProfileSecret(profileId: id, field: .claudeSessionKey), "SECRET1")
        XCTAssertEqual(secrets.loadProfileSecret(profileId: id, field: .cliCredentialsJSON), "SECRET2")
    }

    func testBadEntryKeepsItsCredentialsWithoutAKeychain() throws {
        let json = #"[{"id":"\#(UUID())","name":"Bad","refreshInterval":"fast","claudeSessionKey":"SECRET1"}]"#
        defaults.set(Data(json.utf8), forKey: "profiles_v3")
        makeStore(secretsAvailable: false).saveProfiles([Profile(name: "New")])
        XCTAssertEqual(try storedEntries()[0]["claudeSessionKey"] as? String, "SECRET1")
    }

    func testBadEntryDoesNotReplaceTheCredentialsOfASavedProfileWithTheSameID() throws {
        let good = Profile(name: "Good", claudeSessionKey: "GOOD")
        let json = #"[{"id":"\#(good.id)","name":"Bad","refreshInterval":"fast","claudeSessionKey":"OLD"}]"#
        defaults.set(Data(json.utf8), forKey: "profiles_v3")
        let secrets = InMemorySecretStorage()
        makeStore(secrets).saveProfiles([good])
        XCTAssertEqual(secrets.loadProfileSecret(profileId: good.id, field: .claudeSessionKey), "GOOD")
    }

    func testSetAsideCopyHasNoCredentials() throws {
        // Cut off inside the last value, with escaped quotes and a byte that is not UTF-8.
        var data = Data(#"[{"name":"A","claudeSessionKey" : "SECRET1","cliCredentialsJSON":"{\"t\":\"SECRET2\"}","x":"kept"},{"apiSessionKey":"SECRET3 \"SEC"#.utf8)
        data.insert(0xFF, at: 0)
        defaults.set(data, forKey: "profiles_v3")
        makeStore().saveProfiles([Profile(name: "New")])

        let copy = try XCTUnwrap(defaults.data(forKey: XCTUnwrap(keys("profiles_v3_unreadable_").first)))
        XCTAssertEqual(copy.first, 0xFF)
        XCTAssertEqual(
            String(decoding: copy.dropFirst(), as: UTF8.self),
            #"[{"name":"A","claudeSessionKey" : "REDACTED","cliCredentialsJSON":"REDACTED","x":"kept"},{"apiSessionKey":"REDACTED"#
        )
    }

    // MARK: - Backup

    /// Fails when a credential field is added to `Profile` but not to `secretFieldKeys`.
    func testSecretFieldKeysMatchWhatProfileTreatsAsSecret() throws {
        let profile = Profile(name: "A", claudeSessionKey: "1", apiSessionKey: "2",
                              cliCredentialsJSON: "3", codexCredentialsJSON: "4")
        func encodedKeys(includingSecrets: Bool) throws -> Set<String> {
            let encoder = JSONEncoder()
            encoder.userInfo[Profile.includeSecretsKey] = includingSecrets
            let object = try JSONSerialization.jsonObject(with: encoder.encode(profile)) as? [String: Any]
            return Set(try XCTUnwrap(object).keys)
        }
        let secretKeys = try encodedKeys(includingSecrets: true).subtracting(encodedKeys(includingSecrets: false))
        XCTAssertEqual(secretKeys, ProfileStore.secretFieldKeys)
        XCTAssertEqual(secretKeys.count, KeychainService.ProfileSecretField.allCases.count)
    }

    func testBackupHasNoCredentialsWhenThePlistDoes() throws {
        let store = makeStore(secretsAvailable: false)
        store.saveProfiles([Profile(name: "A", claudeSessionKey: "SECRET1", apiSessionKey: "SECRET2",
                                    cliCredentialsJSON: "SECRET3", codexCredentialsJSON: "SECRET4")])
        var array: [Any] = try storedEntries()
        array.append(["name": "Bad", "apiSessionKey": "SECRET5", "nested": [["cliCredentialsJSON": "SECRET6"]]])
        defaults.set(try JSONSerialization.data(withJSONObject: array), forKey: "profiles_v3")

        store.backUpProfilesIfNeeded(build: "1")

        let backup = String(decoding: try XCTUnwrap(defaults.data(forKey: "profiles_v3_backup_1")), as: UTF8.self)
        XCTAssertFalse(backup.contains("SECRET"))
        for key in ProfileStore.secretFieldKeys {
            XCTAssertFalse(backup.contains(key), key)
        }
        XCTAssertTrue(backup.contains("Bad"))
        let stored = String(decoding: try XCTUnwrap(defaults.data(forKey: "profiles_v3")), as: UTF8.self)
        XCTAssertTrue(stored.contains("SECRET1"), "the backup must not change the stored profiles")
    }

    func testBackupRunsOncePerBuildAndKeepsTheNewestTwo() throws {
        let store = makeStore()
        try storeProfiles(["A"], bad: [])
        store.backUpProfilesIfNeeded(build: "1", now: Date(timeIntervalSince1970: 1))
        let first = defaults.data(forKey: "profiles_v3_backup_1")
        XCTAssertNotNil(first)

        try storeProfiles(["Changed"], bad: [])
        store.backUpProfilesIfNeeded(build: "1", now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(defaults.data(forKey: "profiles_v3_backup_1"), first)

        store.backUpProfilesIfNeeded(build: "2", now: Date(timeIntervalSince1970: 3))
        store.backUpProfilesIfNeeded(build: "3", now: Date(timeIntervalSince1970: 4))
        XCTAssertEqual(Set(keys("profiles_v3_backup_")), ["profiles_v3_backup_2", "profiles_v3_backup_3"])
        XCTAssertNil(defaults.object(forKey: "profiles_v3_backup_1.date"))
    }

    func testManagerBacksUpBeforeItSaves() throws {
        try storeProfiles([], bad: [("Bad", 0)])
        let manager = makeManager(makeStore())
        manager.loadProfiles()
        manager.loadProfiles()

        let backups = keys("profiles_v3_backup_")
        XCTAssertEqual(backups.count, 1)
        let data = try XCTUnwrap(defaults.data(forKey: backups[0]))
        let entries = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(entries.map { $0["name"] as? String }, ["Bad"])
    }
}
