import XCTest
@testable import Claude_Usage

/// Codex folders: Keychain account derivation, discovery, credential store
/// selection, and the per-profile folder path.
@MainActor
final class CodexHomeTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func makeHome(_ name: String, files: [String: String] = [:]) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (file, contents) in files {
            try contents.write(to: url.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        return url
    }

    // MARK: - Identity

    func testKeychainAccountMatchesCodexDerivation() {
        // SHA-256("/nonexistent/.codex") truncated to 16 hex characters.
        let home = CodexHome(url: URL(fileURLWithPath: "/nonexistent/.codex"))
        XCTAssertEqual(home.path, "/nonexistent/.codex")
        XCTAssertEqual(home.keychainAccount, "cli|9571d6c99fb0e3f4")
    }

    func testSymlinkedFolderEqualsItsTarget() throws {
        let target = try makeHome(".codex-work")
        let link = root.appendingPathComponent(".codex-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertEqual(CodexHome(url: link), CodexHome(url: target))
        XCTAssertEqual(CodexHome(url: link).keychainAccount, CodexHome(url: target).keychainAccount)
    }

    func testDefaultHomeHonorsCodexHomeVariable() throws {
        let url = try makeHome(".codex-env")
        XCTAssertEqual(CodexHome.defaultHome(env: ["CODEX_HOME": url.path]), CodexHome(url: url))
        XCTAssertTrue(CodexHome.defaultHome(env: ["CODEX_HOME": " "]).path.hasSuffix("/.codex"))
    }

    // MARK: - Discovery

    func testDiscoverFindsFoldersCodexHasUsed() throws {
        let main = try makeHome(".codex", files: ["config.toml": ""])
        let work = try makeHome(".codex-work", files: ["auth.json": "{}"])
        try makeHome(".codex-empty")
        try makeHome(".other", files: ["config.toml": ""])
        try "x".write(to: root.appendingPathComponent(".codex-file"), atomically: true, encoding: .utf8)
        let chosen = CodexHome(url: try makeHome("elsewhere"))

        let found = CodexHome.discover(in: root, including: [chosen, CodexHome(url: main)])
        XCTAssertEqual(found, [CodexHome(url: main), CodexHome(url: work), chosen])
    }

    // MARK: - Credential store

    func testUsesAuthFile() throws {
        XCTAssertFalse(CodexHome(url: try makeHome(".codex-1")).usesAuthFile)
        XCTAssertTrue(CodexHome(url: try makeHome(".codex-2", files: ["auth.json": "{}"])).usesAuthFile)
        XCTAssertTrue(CodexHome(url: try makeHome(".codex-3", files: [
            "auth.json": "{}", "config.toml": "# cli_auth_credentials_store = \"keyring\""
        ])).usesAuthFile)
        XCTAssertFalse(CodexHome(url: try makeHome(".codex-4", files: [
            "auth.json": "{}", "config.toml": "cli_auth_credentials_store = \"keyring\""
        ])).usesAuthFile, "a leftover auth.json is stale once Codex uses the keyring")
    }

    func testHasLoginIsFalseWithoutAnyLogin() throws {
        XCTAssertFalse(CodexHome(url: try makeHome(".codex-none")).hasLogin)
        XCTAssertTrue(CodexHome(url: try makeHome(".codex-file-login", files: ["auth.json": "{}"])).hasLogin)
    }

    // MARK: - Profile

    func testCodexHomePathRoundTrips() throws {
        let profile = Profile(name: "Work", provider: .codex, codexHomePath: "/Users/me/.codex-work")
        let decoded = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(decoded.codexHomePath, "/Users/me/.codex-work")
        XCTAssertEqual(CodexHome.home(for: decoded).path, "/Users/me/.codex-work")
    }

    func testProfileWithoutFolderUsesTheDefault() throws {
        let decoded = try JSONDecoder().decode(
            Profile.self, from: JSONEncoder().encode(Profile(name: "Codex", provider: .codex)))
        XCTAssertNil(decoded.codexHomePath)
        XCTAssertEqual(CodexHome.home(for: decoded), CodexHome.defaultHome())
    }

    func testChosenFolderCountsAsCredentials() throws {
        let empty = try makeHome(".codex-chosen")
        XCTAssertTrue(Profile(name: "Work", provider: .codex, codexHomePath: empty.path).hasUsageCredentials)
    }

    // MARK: - Choosing a folder

    func testChoosingAnotherFolderDropsTheOldAccountsUsage() throws {
        let old = CodexHome(url: try makeHome(".codex-old"))
        let new = CodexHome(url: try makeHome(".codex-new"))
        let profile = Profile(name: "Work", provider: .codex, codexHomePath: old.path, claudeUsage: .empty)

        let changed = profile.selectingCodexHome(new)
        XCTAssertEqual(changed.codexHomePath, new.path)
        XCTAssertNil(changed.claudeUsage)
        XCTAssertNotNil(profile.selectingCodexHome(old).claudeUsage)
    }

    func testLoginIsReadFromAuthFileWithoutTheCLI() async throws {
        // {"email":"me@example.com"} as an unsigned JWT payload.
        let token = "e30.eyJlbWFpbCI6Im1lQGV4YW1wbGUuY29tIn0.x"
        let home = CodexHome(url: try makeHome(".codex-a", files: [
            "auth.json": #"{"tokens": {"access_token": "a", "id_token": "\#(token)"}}"#
        ]))
        let login = await CodexLogin.read(home) { throw CodexCLIError.notInstalled }
        XCTAssertEqual(login, .signedIn(email: "me@example.com"))
    }

    func testLoginReportsAMissingCLI() async throws {
        let home = CodexHome(url: try makeHome(".codex-b"))
        let login = await CodexLogin.read(home) { throw CodexCLIError.notInstalled }
        XCTAssertEqual(login, .unavailable("error.codex_cli_not_found".localized))
    }
}
