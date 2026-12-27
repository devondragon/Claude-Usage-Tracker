//
//  CodexUsageProvider.swift
//  Claude Usage
//
//  Created by Claude Code on 2026-07-15.
//

import Foundation

final class CodexUsageProvider: UsageProviderService {
    static let shared = CodexUsageProvider()

    let provider: Provider = .codex

    private let authService = CodexAuthService.shared
    private let apiService = CodexAPIService.shared

    private init() {}

    func hasCredentials(for profile: Profile) -> Bool {
        profile.hasUsageCredentials
    }

    /// Pasted credentials and auth.json logins: load → refresh if stale (>8 days) →
    /// fetch → map. On a 401/403 (access token expired before the 8-day mark), force
    /// one refresh and retry once. Any other login, such as one in the keychain, is
    /// left to the Codex CLI, which owns those tokens and refreshes them itself.
    func fetchUsage(for profile: Profile) async throws -> ClaudeUsage {
        let home = CodexHome.home(for: profile)
        if profile.codexCredentialsJSON == nil {
            // A Codex folder holds ONE signed-in account. Without this check, two
            // profiles on the same folder would both display (and record into their
            // history) that account's stats. Mirrors the Anthropic provider's
            // system-keychain rule.
            let (activeProfileId, allProfiles) = await MainActor.run {
                (ProfileManager.shared.activeProfile?.id, ProfileManager.shared.profiles)
            }
            guard Self.mayUseSharedLogin(profile, activeProfileId: activeProfileId, profiles: allProfiles) else {
                throw AppError(
                    code: .providerCredentialsNotFound,
                    message: "error.codex_credentials_not_found".localized,
                    technicalDetails: "Non-active profile '\(profile.name)' has no pasted Codex credentials, and the login in \(home.displayPath) could belong to another Codex profile",
                    isRecoverable: true,
                    recoverySuggestion: "error.codex_credentials_not_found.suggestion".localized
                )
            }
            guard home.usesAuthFile else {
                return try await fetchUsageFromCLI(home: home, previous: profile.claudeUsage)
            }
        }

        var credentials = try authService.loadCredentials(for: profile)
        credentials = try await authService.refreshIfNeeded(credentials, for: profile)

        let previousUsage = profile.claudeUsage
        do {
            let response = try await apiService.fetchUsage(credentials: credentials, home: home)
            return CodexAPIService.mapToUsage(response, previous: previousUsage)
        } catch let error as AppError where error.code == .providerAuthExpired {
            guard !credentials.refreshToken.isEmpty else { throw error }
            let refreshed = try await authService.refreshIfNeeded(credentials, for: profile, force: true)
            let response = try await apiService.fetchUsage(credentials: refreshed, home: home)
            return CodexAPIService.mapToUsage(response, previous: previousUsage)
        }
    }

    // MARK: - Codex CLI

    private func fetchUsageFromCLI(home: CodexHome, previous: ClaudeUsage?) async throws -> ClaudeUsage {
        do {
            let data = try await CodexCLILocator.client().rateLimits(home: home)
            guard let response = CodexUsageResponse(appServerResult: data) else {
                throw CodexCLIError.failed("account/rateLimits/read returned no rateLimits object")
            }
            return CodexAPIService.mapToUsage(response, previous: previous)
        } catch let error as CodexCLIError {
            LoggingService.shared.logError("Codex: app-server request failed for \(home.displayPath)", error: error)
            throw Self.appError(for: error)
        }
    }

    static func appError(for error: CodexCLIError) -> AppError {
        switch error {
        case .notInstalled:
            return AppError(
                code: .providerCredentialsNotFound,
                message: "error.codex_cli_not_found".localized,
                technicalDetails: "No codex executable found",
                isRecoverable: true,
                recoverySuggestion: "error.codex_cli_not_found.suggestion".localized
            )
        case .notSignedIn:
            return AppError(
                code: .providerCredentialsNotFound,
                message: "error.codex_credentials_not_found".localized,
                technicalDetails: "The Codex folder has no login",
                isRecoverable: true,
                recoverySuggestion: "error.codex_credentials_not_found.suggestion".localized
            )
        case .failed(let details):
            return AppError(
                code: .apiServerError,
                message: "error.codex_cli_failed".localized,
                technicalDetails: details,
                isRecoverable: true
            )
        }
    }

    // MARK: - Shared logins

    /// Whether `profile`, which has no pasted Codex credentials, may use the login in
    /// its Codex folder.
    ///
    /// The active profile always may. A non-active profile may only when no other
    /// profile without pasted credentials uses the same folder: the login then has no
    /// other profile it could belong to, so a Codex profile shown next to an active
    /// Claude profile keeps refreshing (#335). When several share a folder, its login
    /// stays reserved for the active one.
    static func mayUseSharedLogin(_ profile: Profile, activeProfileId: UUID?, profiles: [Profile]) -> Bool {
        if profile.id == activeProfileId { return true }
        let home = CodexHome.home(for: profile)
        return !profiles.contains {
            $0.id != profile.id && $0.provider == .codex && $0.codexCredentialsJSON == nil
                && CodexHome.home(for: $0) == home
        }
    }
}
