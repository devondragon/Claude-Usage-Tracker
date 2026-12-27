import XCTest
@testable import Claude_Usage

/// Codex provider: auth.json parsing (both shapes, both key styles), JWT
/// claim extraction, write-back key preservation, wham/usage decoding
/// tolerance, window normalization by duration, and usage mapping.
final class CodexProviderTests: XCTestCase {

    // MARK: - auth.json parsing

    func testParseOAuthTokensSnakeCase() throws {
        let json = """
        {
            "tokens": {
                "access_token": "at-123",
                "refresh_token": "rt-456",
                "id_token": "id-789",
                "account_id": "acc-1"
            },
            "last_refresh": "2026-07-10T12:00:00.000Z"
        }
        """
        let credentials = try XCTUnwrap(CodexAuthService.parse(Data(json.utf8)))
        XCTAssertEqual(credentials.accessToken, "at-123")
        XCTAssertEqual(credentials.refreshToken, "rt-456")
        XCTAssertEqual(credentials.idToken, "id-789")
        XCTAssertEqual(credentials.accountId, "acc-1")
        XCTAssertNotNil(credentials.lastRefresh)
    }

    func testParseOAuthTokensCamelCase() throws {
        let json = """
        {
            "tokens": {
                "accessToken": "at-123",
                "refreshToken": "rt-456",
                "idToken": "id-789",
                "accountId": "acc-1"
            },
            "last_refresh": "2026-07-10T12:00:00Z"
        }
        """
        let credentials = try XCTUnwrap(CodexAuthService.parse(Data(json.utf8)))
        XCTAssertEqual(credentials.accessToken, "at-123")
        XCTAssertEqual(credentials.refreshToken, "rt-456")
        XCTAssertNotNil(credentials.lastRefresh, "non-fractional ISO8601 must parse too")
    }

    func testParseAPIKeyOnlyShape() throws {
        let json = """
        {"OPENAI_API_KEY": "sk-test-123"}
        """
        let credentials = try XCTUnwrap(CodexAuthService.parse(Data(json.utf8)))
        XCTAssertEqual(credentials.accessToken, "sk-test-123")
        XCTAssertTrue(credentials.refreshToken.isEmpty)
        XCTAssertFalse(credentials.needsRefresh, "API-key credentials must never be refreshed")
    }

    func testParseGarbageReturnsNil() {
        XCTAssertNil(CodexAuthService.parse(Data("not json".utf8)))
        XCTAssertNil(CodexAuthService.parse(Data("{}".utf8)))
        XCTAssertNil(CodexAuthService.parse(Data("{\"tokens\": {}}".utf8)))
    }

    // MARK: - Refresh policy

    func testNeedsRefreshWhenLastRefreshOld() {
        let old = Date().addingTimeInterval(-9 * 24 * 60 * 60)
        let credentials = CodexCredentials(accessToken: "at", refreshToken: "rt", idToken: nil, accountId: nil, lastRefresh: old)
        XCTAssertTrue(credentials.needsRefresh)
    }

    func testNoRefreshWhenRecent() {
        let recent = Date().addingTimeInterval(-1 * 24 * 60 * 60)
        let credentials = CodexCredentials(accessToken: "at", refreshToken: "rt", idToken: nil, accountId: nil, lastRefresh: recent)
        XCTAssertFalse(credentials.needsRefresh)
    }

    func testNeedsRefreshWhenLastRefreshMissing() {
        let credentials = CodexCredentials(accessToken: "at", refreshToken: "rt", idToken: nil, accountId: nil, lastRefresh: nil)
        XCTAssertTrue(credentials.needsRefresh)
    }

    // MARK: - JWT claims

    private func makeJWT(payload: [String: Any]) -> String {
        let header = Data("{\"alg\":\"none\"}".utf8).base64EncodedString()
        let body = try! JSONSerialization.data(withJSONObject: payload)
        let payloadSegment = body.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(header).\(payloadSegment).sig"
    }

    func testAccountIdFromNestedAuthClaim() {
        let jwt = makeJWT(payload: [
            "email": "dev@example.com",
            "https://api.openai.com/auth": ["chatgpt_account_id": "acc-jwt-1"]
        ])
        let credentials = CodexCredentials(accessToken: "at", refreshToken: "rt", idToken: jwt, accountId: nil, lastRefresh: nil)
        XCTAssertEqual(credentials.resolvedAccountId, "acc-jwt-1")
        XCTAssertEqual(credentials.email, "dev@example.com")
    }

    func testAccountIdFromTopLevelClaim() {
        let jwt = makeJWT(payload: ["chatgpt_account_id": "acc-top"])
        let credentials = CodexCredentials(accessToken: "at", refreshToken: "rt", idToken: jwt, accountId: nil, lastRefresh: nil)
        XCTAssertEqual(credentials.resolvedAccountId, "acc-top")
    }

    func testExplicitAccountIdWinsOverJWT() {
        let jwt = makeJWT(payload: ["chatgpt_account_id": "acc-jwt"])
        let credentials = CodexCredentials(accessToken: "at", refreshToken: "rt", idToken: jwt, accountId: "acc-explicit", lastRefresh: nil)
        XCTAssertEqual(credentials.resolvedAccountId, "acc-explicit")
    }

    // MARK: - Write-back serialization

    func testSerializePreservesUnknownTopLevelKeys() throws {
        let existing = """
        {"tokens": {"access_token": "old"}, "some_future_key": {"a": 1}, "OPENAI_API_KEY": "sk-x"}
        """
        let credentials = CodexCredentials(accessToken: "new-at", refreshToken: "new-rt", idToken: "new-id", accountId: "acc", lastRefresh: Date())
        let serialized = try XCTUnwrap(CodexAuthService.serializeAuthJSON(credentials, mergingInto: existing))
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(serialized.utf8)) as? [String: Any])

        XCTAssertNotNil(dict["some_future_key"], "unknown keys written by the Codex CLI must survive write-back")
        XCTAssertEqual(dict["OPENAI_API_KEY"] as? String, "sk-x")
        let tokens = try XCTUnwrap(dict["tokens"] as? [String: Any])
        XCTAssertEqual(tokens["access_token"] as? String, "new-at")
        XCTAssertEqual(tokens["refresh_token"] as? String, "new-rt")
        XCTAssertNotNil(dict["last_refresh"])
    }

    // MARK: - wham/usage decoding

    private func decodeResponse(_ json: String) throws -> CodexUsageResponse {
        try JSONDecoder().decode(CodexUsageResponse.self, from: Data(json.utf8))
    }

    func testDecodeFullResponse() throws {
        let json = """
        {
            "plan_type": "plus",
            "rate_limit": {
                "primary_window": {"used_percent": 42, "reset_at": 1789000000, "limit_window_seconds": 18000},
                "secondary_window": {"used_percent": 17, "reset_at": 1789500000, "limit_window_seconds": 604800}
            },
            "credits": {"has_credits": true, "unlimited": false, "balance": "12.50"}
        }
        """
        let response = try decodeResponse(json)
        XCTAssertEqual(response.planType, "plus")
        XCTAssertEqual(response.rateLimit?.primaryWindow?.usedPercent, 42)
        XCTAssertEqual(response.rateLimit?.secondaryWindow?.limitWindowSeconds, 604800)
        XCTAssertEqual(response.credits?.balance, 12.50, "string balances must parse")
    }

    func testDecodeMissingSecondaryWindowAndCredits() throws {
        let json = """
        {
            "plan_type": "free",
            "rate_limit": {"primary_window": {"used_percent": 90, "reset_at": 1789000000, "limit_window_seconds": 18000}}
        }
        """
        let response = try decodeResponse(json)
        XCTAssertNil(response.rateLimit?.secondaryWindow)
        XCTAssertNil(response.credits)
    }

    func testDecodeToleratesUnknownAndMalformedFields() throws {
        let json = """
        {
            "plan_type": "some_new_plan",
            "rate_limit": {
                "primary_window": {"used_percent": 10, "reset_at": 1789000000, "limit_window_seconds": 18000},
                "individual_limit": {"limit": "weird"}
            },
            "individual_limit": [1, 2],
            "additional_rate_limits": [{"limit_name": "GPT-5.3-Codex-Spark", "rate_limit": "garbage"}],
            "credits": {"has_credits": "not-a-bool"}
        }
        """
        let response = try decodeResponse(json)
        XCTAssertEqual(response.planType, "some_new_plan", "unknown plan types must pass through as raw strings")
        XCTAssertEqual(response.rateLimit?.primaryWindow?.usedPercent, 10)
        XCTAssertEqual(response.credits?.hasCredits, false, "malformed bool degrades to false")
    }

    // MARK: - Window normalization (by duration, not position)

    private func window(_ percent: Double, minutes: Int?) -> CodexRateWindow {
        CodexRateWindow(usedPercent: percent, resetAt: 1789000000, limitWindowSeconds: minutes.map { $0 * 60 })
    }

    func testNormalizeStandardOrder() {
        let result = CodexRateWindowNormalizer.normalize(
            primary: window(42, minutes: 300),
            secondary: window(17, minutes: 10080)
        )
        XCTAssertEqual(result.session?.usedPercent, 42)
        XCTAssertEqual(result.weekly?.usedPercent, 17)
    }

    func testNormalizeSwappedOrder() {
        let result = CodexRateWindowNormalizer.normalize(
            primary: window(17, minutes: 10080),
            secondary: window(42, minutes: 300)
        )
        XCTAssertEqual(result.session?.usedPercent, 42, "windows must be classified by duration, not position")
        XCTAssertEqual(result.weekly?.usedPercent, 17)
    }

    func testNormalizeLoneWeeklyWindow() {
        let result = CodexRateWindowNormalizer.normalize(
            primary: window(17, minutes: 10080),
            secondary: nil
        )
        XCTAssertNil(result.session)
        XCTAssertEqual(result.weekly?.usedPercent, 17)
    }

    func testNormalizeUnknownDurationDefaultsToSession() {
        let result = CodexRateWindowNormalizer.normalize(
            primary: window(50, minutes: 123),
            secondary: nil
        )
        XCTAssertEqual(result.session?.usedPercent, 50)
        XCTAssertNil(result.weekly)
    }

    func testNormalizeUnknownPrimaryWithSessionSecondary() {
        // A recognized session window must win the session slot even when the
        // other window has an unrecognized duration (e.g. a future 6h window).
        let result = CodexRateWindowNormalizer.normalize(
            primary: window(50, minutes: 360),
            secondary: window(42, minutes: 300)
        )
        XCTAssertEqual(result.session?.usedPercent, 42)
        XCTAssertEqual(result.weekly?.usedPercent, 50)
    }

    // MARK: - Usage mapping

    func testMapToUsagePopulatesPercentagesAndZeroTokens() throws {
        let response = try decodeResponse("""
        {
            "plan_type": "pro",
            "rate_limit": {
                "primary_window": {"used_percent": 42, "reset_at": 1789000000, "limit_window_seconds": 18000},
                "secondary_window": {"used_percent": 17, "reset_at": 1789500000, "limit_window_seconds": 604800}
            },
            "credits": {"has_credits": true, "unlimited": true, "balance": 3.5}
        }
        """)
        let usage = CodexAPIService.mapToUsage(response)

        XCTAssertEqual(usage.sessionPercentage, 42)
        XCTAssertEqual(usage.sessionResetTime, Date(timeIntervalSince1970: 1789000000))
        XCTAssertEqual(usage.weeklyPercentage, 17)
        XCTAssertEqual(usage.weeklyResetTime, Date(timeIntervalSince1970: 1789500000))
        XCTAssertEqual(usage.sessionTokensUsed, 0)
        XCTAssertEqual(usage.weeklyTokensUsed, 0)
        XCTAssertEqual(usage.weeklyLimit, 0, "no placeholder token limit for Codex")
        XCTAssertEqual(usage.opusWeeklyTokensUsed, 0)
        XCTAssertEqual(usage.planType, "pro")
        XCTAssertEqual(usage.creditsBalance, 3.5)
        XCTAssertEqual(usage.creditsUnlimited, true)
    }

    // MARK: - Codex Pro has no five-hour limit (#342, upstream 44062b0)

    func testProIgnoresSessionLimitEvenWhenAPIReportsAWindow() {
        let sessionReset = Int(Date().addingTimeInterval(60 * 60).timeIntervalSince1970)
        let response = CodexUsageResponse(
            planType: "pro",
            rateLimit: CodexRateLimitDetails(
                primaryWindow: CodexRateWindow(usedPercent: 99, resetAt: sessionReset, limitWindowSeconds: 18000),
                secondaryWindow: CodexRateWindow(usedPercent: 17, resetAt: nil, limitWindowSeconds: 604800)
            ),
            credits: nil
        )
        let usage = CodexAPIService.mapToUsage(response)

        XCTAssertTrue(usage.planHasNoSessionLimit)
        XCTAssertEqual(usage.weeklyPercentage, 17)
    }

    func testProWeeklyOnlyWindowHasNoSessionLimit() throws {
        let response = try decodeResponse("""
        {
            "plan_type": "pro",
            "rate_limit": {
                "primary_window": {"used_percent": 37, "reset_at": 1789500000, "limit_window_seconds": 604800}
            }
        }
        """)
        let usage = CodexAPIService.mapToUsage(response)

        XCTAssertTrue(usage.planHasNoSessionLimit)
        XCTAssertEqual(usage.weeklyPercentage, 37)
        XCTAssertEqual(usage.weeklyResetTime, Date(timeIntervalSince1970: 1789500000))
    }

    func testOtherPlansKeepSessionLimits() {
        for plan in ["plus", "business", "some_new_plan", nil] {
            let response = CodexUsageResponse(
                planType: plan,
                rateLimit: CodexRateLimitDetails(
                    primaryWindow: CodexRateWindow(usedPercent: 42, resetAt: nil, limitWindowSeconds: 18000),
                    secondaryWindow: nil
                ),
                credits: nil
            )
            let usage = CodexAPIService.mapToUsage(response)

            XCTAssertFalse(usage.planHasNoSessionLimit, "Unexpected session behavior for \(plan ?? "nil")")
            XCTAssertEqual(usage.effectiveSessionPercentage, 42)
        }
    }

    func testWeeklyOnlyResponseWithoutProPlanKeepsSessionLimit() throws {
        let response = try decodeResponse("""
        {
            "plan_type": "plus",
            "rate_limit": {
                "primary_window": {"used_percent": 12, "reset_at": 1789500000, "limit_window_seconds": 604800}
            }
        }
        """)
        XCTAssertFalse(CodexAPIService.mapToUsage(response).planHasNoSessionLimit)
    }

    func testMapToUsageMissingWeeklyGivesZeroPercent() throws {
        let response = try decodeResponse("""
        {"rate_limit": {"primary_window": {"used_percent": 99, "reset_at": 1789000000, "limit_window_seconds": 18000}}}
        """)
        let usage = CodexAPIService.mapToUsage(response)
        XCTAssertEqual(usage.sessionPercentage, 99)
        XCTAssertEqual(usage.weeklyPercentage, 0)
    }

    func testMapToUsageMissingResetAtReusesPreviousResetTimes() throws {
        // Without reset_at, a reset time Codex reported earlier still holds
        // until it passes.
        let response = try decodeResponse("""
        {"rate_limit": {
            "primary_window": {"used_percent": 10, "limit_window_seconds": 18000},
            "secondary_window": {"used_percent": 5, "limit_window_seconds": 604800}
        }}
        """)
        var previous = ClaudeUsage.empty
        previous.sessionResetTime = Date().addingTimeInterval(2 * 60 * 60)
        previous.weeklyResetTime = Date().addingTimeInterval(3 * 24 * 60 * 60)

        let usage = CodexAPIService.mapToUsage(response, previous: previous)
        XCTAssertEqual(usage.sessionResetTime, previous.sessionResetTime)
        XCTAssertEqual(usage.weeklyResetTime, previous.weeklyResetTime)
        XCTAssertTrue(usage.sessionResetKnown)
        XCTAssertTrue(usage.weeklyResetKnown)
    }

    func testMapToUsageMissingResetAtIgnoresExpiredPreviousResetTimes() throws {
        let response = try decodeResponse("""
        {"rate_limit": {"primary_window": {"used_percent": 10, "limit_window_seconds": 18000}}}
        """)
        var previous = ClaudeUsage.empty
        previous.sessionResetTime = Date().addingTimeInterval(-60)  // already elapsed

        let usage = CodexAPIService.mapToUsage(response, previous: previous)
        XCTAssertGreaterThan(usage.sessionResetTime, Date(), "an elapsed previous reset must not be carried forward")
        XCTAssertNil(usage.knownSessionResetTime, "the replacement date is a placeholder")
    }

    func testMapToUsageMissingResetAtIsUnknownAndIsNotCarriedForward() throws {
        let response = try decodeResponse("""
        {"rate_limit": {
            "primary_window": {"used_percent": 10, "limit_window_seconds": 18000},
            "secondary_window": {"used_percent": 5, "limit_window_seconds": 604800}
        }}
        """)
        let first = CodexAPIService.mapToUsage(response)
        let second = CodexAPIService.mapToUsage(response, previous: first)
        for usage in [first, second] {
            XCTAssertNil(usage.knownSessionResetTime)
            XCTAssertNil(usage.knownWeeklyResetTime)
            XCTAssertEqual(usage.sessionPercentage, 10)
        }
    }

    // MARK: - config.toml base URL

    func testParseChatGPTBaseURLFromConfig() {
        let toml = """
        # codex config
        model = "gpt-5"
        chatgpt_base_url = "https://enterprise.example.com/proxy"  # comment
        """
        XCTAssertEqual(CodexAPIService.parseChatGPTBaseURL(from: toml), "https://enterprise.example.com/proxy")
    }

    func testParseChatGPTBaseURLIgnoresCommentedOutLine() {
        let toml = """
        # chatgpt_base_url = "https://old-proxy.corp.com"
        model = "gpt-5"
        """
        XCTAssertNil(CodexAPIService.parseChatGPTBaseURL(from: toml), "a fully commented-out line must not be treated as the active setting")
    }

    func testUsageURLDefaultsToWhamPath() {
        let url = CodexAPIService.shared.usageURL(home: .defaultHome(env: [:]), configContents: "")
        XCTAssertEqual(url.absoluteString, "https://chatgpt.com/backend-api/wham/usage")
    }

    func testUsageURLNonBackendBaseUsesCodexPath() {
        let url = CodexAPIService.shared.usageURL(home: .defaultHome(env: [:]), configContents: "chatgpt_base_url = \"https://proxy.corp.com\"")
        XCTAssertEqual(url.absoluteString, "https://proxy.corp.com/api/codex/usage")
    }

    func testUsageURLBareChatGPTHostGetsBackendAPI() {
        let url = CodexAPIService.shared.usageURL(home: .defaultHome(env: [:]), configContents: "chatgpt_base_url = \"https://chatgpt.com/\"")
        XCTAssertEqual(url.absoluteString, "https://chatgpt.com/backend-api/wham/usage")
    }

    // MARK: - Shared Codex login (#335)

    func testActiveProfileMayUseSharedAuthFile() {
        let codex = Profile(name: "Codex", provider: .codex)
        let other = Profile(name: "Codex 2", provider: .codex)
        XCTAssertTrue(CodexUsageProvider.mayUseSharedLogin(codex, activeProfileId: codex.id, profiles: [codex, other]))
    }

    func testLoneCodexProfileMayUseSharedAuthFileWhileInactive() {
        let claude = Profile(name: "Claude", provider: .anthropic)
        let codex = Profile(name: "Codex", provider: .codex)
        XCTAssertTrue(CodexUsageProvider.mayUseSharedLogin(codex, activeProfileId: claude.id, profiles: [claude, codex]))
    }

    func testCodexProfileWithPastedCredentialsDoesNotMakeTheFileAmbiguous() {
        let claude = Profile(name: "Claude", provider: .anthropic)
        let pasted = Profile(name: "Codex pasted", provider: .codex, codexCredentialsJSON: "{}")
        let shared = Profile(name: "Codex shared", provider: .codex)
        XCTAssertTrue(CodexUsageProvider.mayUseSharedLogin(shared, activeProfileId: claude.id, profiles: [claude, pasted, shared]))
    }

    func testTwoCredentialLessCodexProfilesKeepTheFileForTheActiveOne() {
        let claude = Profile(name: "Claude", provider: .anthropic)
        let first = Profile(name: "Codex 1", provider: .codex)
        let second = Profile(name: "Codex 2", provider: .codex)
        let all = [claude, first, second]
        XCTAssertFalse(CodexUsageProvider.mayUseSharedLogin(first, activeProfileId: claude.id, profiles: all))
        XCTAssertFalse(CodexUsageProvider.mayUseSharedLogin(second, activeProfileId: claude.id, profiles: all))
        XCTAssertTrue(CodexUsageProvider.mayUseSharedLogin(first, activeProfileId: first.id, profiles: all))
    }

    func testProfilesWithDifferentFoldersDoNotShareALogin() {
        let claude = Profile(name: "Claude", provider: .anthropic)
        let personal = Profile(name: "Personal", provider: .codex)
        let work = Profile(name: "Work", provider: .codex, codexHomePath: "/nonexistent/.codex-work")
        let all = [claude, personal, work]
        XCTAssertTrue(CodexUsageProvider.mayUseSharedLogin(personal, activeProfileId: claude.id, profiles: all))
        XCTAssertTrue(CodexUsageProvider.mayUseSharedLogin(work, activeProfileId: claude.id, profiles: all))
    }

    func testProfilesOnTheSameFolderThroughASymlinkShareALogin() throws {
        let folder = try makeFolder()
        let link = folder.appendingPathExtension("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        defer { try? FileManager.default.removeItem(at: link) }

        let first = Profile(name: "Codex 1", provider: .codex, codexHomePath: folder.path)
        let second = Profile(name: "Codex 2", provider: .codex, codexHomePath: link.path)
        XCTAssertFalse(CodexUsageProvider.mayUseSharedLogin(second, activeProfileId: first.id, profiles: [first, second]))
    }

    // MARK: - Codex folder

    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("codex-provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testAuthFileIsReadAndWrittenInTheProfilesFolder() throws {
        let home = CodexHome(url: try makeFolder())
        try #"{"tokens": {"access_token": "old", "refresh_token": "r1"}, "kept": 1}"#
            .write(to: home.authFileURL, atomically: true, encoding: .utf8)
        let profile = Profile(name: "Work", provider: .codex, codexHomePath: home.path)

        var credentials = try CodexAuthService.shared.loadCredentials(for: profile)
        XCTAssertEqual(credentials.accessToken, "old")

        credentials.accessToken = "new"
        try CodexAuthService.shared.writeBackToAuthFile(credentials, in: home)
        XCTAssertEqual(try CodexAuthService.shared.loadFromAuthFile(in: home).accessToken, "new")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: home.authFileURL)) as? [String: Any]
        XCTAssertEqual(json?["kept"] as? Int, 1)
    }

    func testUsageURLReadsTheFoldersConfig() throws {
        let home = CodexHome(url: try makeFolder())
        try #"chatgpt_base_url = "https://proxy.corp.com""#.write(to: home.configURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(CodexAPIService.shared.usageURL(home: home).absoluteString, "https://proxy.corp.com/api/codex/usage")
    }

    // MARK: - Plans without windows

    func testMapToUsageWithoutWindowsReportsNoLimits() {
        let usage = CodexAPIService.mapToUsage(CodexUsageResponse(
            planType: "ent26",
            rateLimit: CodexRateLimitDetails(primaryWindow: nil, secondaryWindow: nil),
            credits: CodexCreditDetails(hasCredits: true, unlimited: false, balance: 0)
        ))
        XCTAssertTrue(usage.hasNoUsageWindows)
        XCTAssertEqual(usage.creditsBalance, 0)
        XCTAssertEqual(usage.planType, "ent26")
    }

    func testMapToUsageFlagsOnlyTheMissingWindow() {
        let weekly = CodexRateWindow(usedPercent: 5, resetAt: 1789500000, limitWindowSeconds: 604800)
        let usage = CodexAPIService.mapToUsage(CodexUsageResponse(
            planType: "plus", rateLimit: CodexRateLimitDetails(primaryWindow: weekly, secondaryWindow: nil), credits: nil))
        XCTAssertFalse(usage.hasSessionWindow)
        XCTAssertTrue(usage.hasWeeklyWindow)
        XCTAssertFalse(usage.hasNoUsageWindows)
    }

    // MARK: - CLI errors

    func testCLIErrorsMapToAppErrors() {
        XCTAssertEqual(CodexUsageProvider.appError(for: .notInstalled).code, .providerCredentialsNotFound)
        XCTAssertEqual(CodexUsageProvider.appError(for: .notInstalled).message, "error.codex_cli_not_found".localized)
        XCTAssertEqual(CodexUsageProvider.appError(for: .notSignedIn).message, "error.codex_credentials_not_found".localized)
        let failed = CodexUsageProvider.appError(for: .failed("backend down"))
        XCTAssertEqual(failed.code, .apiServerError)
        XCTAssertEqual(failed.technicalDetails, "backend down")
        XCTAssertNotEqual(failed.message, "error.codex_cli_failed", "the string must be localized")
    }
}
