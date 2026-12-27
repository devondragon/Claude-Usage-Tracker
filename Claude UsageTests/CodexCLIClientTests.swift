import XCTest
@testable import Claude_Usage

/// `codex app-server` client, driven against fake `codex` scripts.
@MainActor
final class CodexCLIClientTests: XCTestCase {

    private var root: URL!
    private var home: CodexHome!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        home = CodexHome(url: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A server that answers `initialize`, then prints `reply` for the next request.
    private func client(replying reply: String, timeout: TimeInterval = 10) throws -> CodexCLIClient {
        try client(script: """
        while IFS= read -r line; do
          case "$line" in
            *'"method":"initialize"'*) echo '{"id":1,"result":{}}' ;;
            *'"id":2'*) echo '{"method":"remoteControl/status/changed","params":{}}'; echo "\(reply)" ;;
          esac
        done
        """, timeout: timeout)
    }

    private func client(script: String, timeout: TimeInterval = 10) throws -> CodexCLIClient {
        let url = root.appendingPathComponent("codex")
        try "#!/bin/bash\n\(script)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return CodexCLIClient(executable: url.path, timeout: timeout)
    }

    private func assertFails(
        _ client: CodexCLIClient, with matches: (CodexCLIError) -> Bool, line: UInt = #line
    ) async {
        do {
            _ = try await client.rateLimits(home: home)
            XCTFail("expected an error", line: line)
        } catch let error as CodexCLIError {
            XCTAssertTrue(matches(error), "\(error)", line: line)
        } catch {
            XCTFail("unexpected \(error)", line: line)
        }
    }

    // MARK: - Requests

    func testReturnsTheReplyAndIgnoresNotifications() async throws {
        let client = try client(replying: #"{\"id\":2,\"result\":{\"rateLimits\":{\"planType\":\"plus\"}}}"#)
        let data = try await client.rateLimits(home: home)
        XCTAssertEqual(CodexUsageResponse(appServerResult: data)?.planType, "plus")
    }

    func testPassesTheFolderToCodex() async throws {
        let client = try client(replying: #"{\"id\":2,\"result\":{\"account\":{\"email\":\"$CODEX_HOME\",\"planType\":\"team\"}}}"#)
        let account = try await client.account(home: home)
        XCTAssertEqual(account, CodexCLIAccount(email: home.path, planType: "team"))
    }

    func testNullAccountIsNotSignedIn() async throws {
        let client = try client(replying: #"{\"id\":2,\"result\":{\"account\":null}}"#)
        let account = try await client.account(home: home)
        XCTAssertNil(account)
    }

    // MARK: - Failures

    func testAuthenticationErrorMapsToNotSignedIn() async throws {
        let client = try client(replying: #"{\"id\":2,\"error\":{\"code\":-32600,\"message\":\"codex account authentication required to read rate limits\"}}"#)
        await assertFails(client) { $0 == .notSignedIn }
    }

    func testOtherErrorsKeepTheirMessage() async throws {
        let client = try client(replying: #"{\"id\":2,\"error\":{\"code\":-32603,\"message\":\"backend down\"}}"#)
        await assertFails(client) { $0 == .failed("backend down") }
    }

    /// The write to a process that is already gone must not raise SIGPIPE, which
    /// would end the app.
    func testImmediateExitFails() async throws {
        let client = try client(script: "exec 0<&-; exit 1")
        for _ in 0..<5 {
            await assertFails(client) { if case .failed = $0 { return true } else { return false } }
        }
    }

    /// The child `sleep` keeps stdout open after the script is terminated.
    func testHangEndsAtTheTimeout() async throws {
        let client = try client(script: "sleep 8", timeout: 0.5)
        let start = Date()
        await assertFails(client) { if case .failed = $0 { return true } else { return false } }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3.5)
    }

    func testMissingExecutableIsNotInstalled() async {
        let client = CodexCLIClient(executable: root.appendingPathComponent("missing").path)
        await assertFails(client) { $0 == .notInstalled }
    }

    // MARK: - Decoding

    func testDecodesWindowsAndCredits() throws {
        let json = """
        {"rateLimits": {"planType": "team",
          "primary": {"usedPercent": 12, "windowDurationMins": 300, "resetsAt": 1798352906},
          "secondary": {"usedPercent": 2, "windowDurationMins": 10080, "resetsAt": 1798845170},
          "credits": {"hasCredits": true, "unlimited": false, "balance": "4.5"}}}
        """
        let response = try XCTUnwrap(CodexUsageResponse(appServerResult: Data(json.utf8)))
        XCTAssertEqual(response.planType, "team")
        XCTAssertEqual(response.rateLimit?.primaryWindow?.usedPercent, 12)
        XCTAssertEqual(response.rateLimit?.primaryWindow?.limitWindowSeconds, 18000)
        XCTAssertEqual(response.rateLimit?.primaryWindow?.resetAt, 1798352906)
        XCTAssertEqual(response.rateLimit?.secondaryWindow?.limitWindowSeconds, 604800)
        XCTAssertEqual(response.credits?.balance, 4.5)
    }

    func testDecodesAPlanWithoutWindows() throws {
        let json = """
        {"rateLimits": {"planType": "ent26", "primary": null, "secondary": null,
          "credits": {"hasCredits": true, "unlimited": false, "balance": "0"}}}
        """
        let response = try XCTUnwrap(CodexUsageResponse(appServerResult: Data(json.utf8)))
        XCTAssertNil(response.rateLimit?.primaryWindow)
        XCTAssertNil(response.rateLimit?.secondaryWindow)
        XCTAssertEqual(response.credits?.balance, 0)
    }

    func testRejectsAResultWithoutRateLimits() {
        XCTAssertNil(CodexUsageResponse(appServerResult: Data("{}".utf8)))
    }
}
