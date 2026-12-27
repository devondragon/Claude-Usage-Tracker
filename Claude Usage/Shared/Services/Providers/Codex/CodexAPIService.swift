//
//  CodexAPIService.swift
//  Claude Usage
//
//  Created by Claude Code on 2026-07-15.
//
//  Fetches Codex usage from the ChatGPT backend
//  (GET {base}/wham/usage) and maps it onto the app's usage model.
//  Endpoint/headers verified against the MIT-licensed CodexBar project.
//

import Foundation

final class CodexAPIService {
    static let shared = CodexAPIService()

    private init() {}

    // MARK: - URL resolution

    /// Base URL: `chatgpt_base_url` from the Codex folder's `config.toml` when set,
    /// else the default ChatGPT backend. Usage path depends on the base:
    /// `/wham/usage` for backend-api bases, `/api/codex/usage` otherwise
    /// (enterprise proxies). `configContents` replaces the file in tests.
    func usageURL(home: CodexHome, configContents: String? = nil) -> URL {
        let contents = configContents ?? (try? String(contentsOf: home.configURL, encoding: .utf8)) ?? ""
        let base = normalizeBaseURL(Self.parseChatGPTBaseURL(from: contents) ?? Constants.APIEndpoints.codexBase)
        let path = base.contains("/backend-api") ? "/wham/usage" : "/api/codex/usage"
        return URL(string: base + path)
            ?? URL(string: Constants.APIEndpoints.codexBase + "/wham/usage")!
    }

    private func normalizeBaseURL(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { trimmed = Constants.APIEndpoints.codexBase }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasPrefix("https://chatgpt.com") || trimmed.hasPrefix("https://chat.openai.com"),
           !trimmed.contains("/backend-api") {
            trimmed += "/backend-api"
        }
        return trimmed
    }

    static func parseChatGPTBaseURL(from contents: String) -> String? {
        CodexHome.configValue("chatgpt_base_url", in: contents)
    }

    // MARK: - Fetch

    func fetchUsage(credentials: CodexCredentials, home: CodexHome) async throws -> CodexUsageResponse {
        let url = usageURL(home: home)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountId = credentials.resolvedAccountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let startTime = Date()
        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode

        NetworkLoggerService.shared.logRequest(
            url: url.absoluteString,
            method: "GET",
            requestBody: nil,
            responseData: data,
            statusCode: statusCode,
            duration: Date().timeIntervalSince(startTime),
            error: nil
        )

        switch statusCode {
        case .some(200...299):
            do {
                return try JSONDecoder().decode(CodexUsageResponse.self, from: data)
            } catch {
                throw AppError(
                    code: .apiParsingFailed,
                    message: "error.codex_invalid_response".localized,
                    technicalDetails: "Failed to decode wham/usage response: \(error.localizedDescription)",
                    isRecoverable: true
                )
            }
        case .some(401), .some(403):
            throw AppError(
                code: .providerAuthExpired,
                message: "error.codex_auth_expired".localized,
                technicalDetails: "wham/usage returned \(statusCode ?? 0)",
                isRecoverable: true,
                recoverySuggestion: "error.codex_auth_expired.suggestion".localized
            )
        default:
            throw AppError(
                code: .apiServerError,
                message: "error.codex_server_error".localized,
                technicalDetails: "wham/usage returned \(statusCode.map(String.init) ?? "no status"): \(String(data: data, encoding: .utf8)?.prefix(200) ?? "")",
                isRecoverable: true
            )
        }
    }

    // MARK: - Mapping

    /// Maps the Codex response onto the app's usage model. Windows are
    /// classified by duration (not position): the ~5h window → session
    /// fields, the ~7d window → weekly fields. Codex reports percentages
    /// only, so token/limit fields stay 0 (the UI hides token-based rows).
    ///
    /// `previous` (the profile's cached usage) anchors the reset-time
    /// fallbacks: when the API omits `reset_at`, a now-relative fallback
    /// would change every fetch, and MenuBarManager's reset detection treats
    /// any minute-level change of the reset time as a reset — spamming usage
    /// history with bogus reset snapshots. Reusing the previous (still
    /// future) reset time keeps the value stable across refreshes.
    static func mapToUsage(_ response: CodexUsageResponse, previous: ClaudeUsage? = nil) -> ClaudeUsage {
        let (session, weekly) = CodexRateWindowNormalizer.normalize(
            primary: response.rateLimit?.primaryWindow,
            secondary: response.rateLimit?.secondaryWindow
        )

        var usage = ClaudeUsage.empty
        usage.weeklyLimit = 0  // .empty uses a placeholder token limit; Codex has none

        // With neither window (some enterprise plans report only credits), the UI
        // says so instead of drawing 0% bars.
        usage.hasSessionWindow = session != nil
        usage.hasWeeklyWindow = weekly != nil

        usage.sessionPercentage = session?.usedPercent ?? 0
        if let sessionReset = session?.resetDate {
            usage.sessionResetTime = sessionReset
        } else if let previousReset = previous?.sessionResetTime, previousReset > Date() {
            usage.sessionResetTime = previousReset
        } else {
            usage.sessionResetTime = Date().addingTimeInterval(TimeInterval(session?.limitWindowSeconds ?? 5 * 60 * 60))
        }

        usage.weeklyPercentage = weekly?.usedPercent ?? 0
        if let weeklyReset = weekly?.resetDate {
            usage.weeklyResetTime = weeklyReset
        } else if let previousReset = previous?.weeklyResetTime, previousReset > Date() {
            usage.weeklyResetTime = previousReset
        } else if let seconds = weekly?.limitWindowSeconds {
            usage.weeklyResetTime = Date().addingTimeInterval(TimeInterval(seconds))
        } else {
            usage.weeklyResetTime = Date().addingTimeInterval(7 * 24 * 60 * 60)
        }

        usage.planType = response.planType
        // Codex Pro has no five-hour limit (#342), so a five-hour window still
        // reported for it is ignored. Unlike upstream, a response without a
        // five-hour window is not enough on its own: on Anthropic that also
        // means an idle session, and it is unverified for Codex.
        usage.planHasNoSessionLimit = response.planType == "pro"
        if let credits = response.credits {
            usage.creditsUnlimited = credits.unlimited
            usage.creditsBalance = credits.balance
        }

        usage.lastUpdated = Date()
        usage.userTimezone = .current
        return usage
    }
}
