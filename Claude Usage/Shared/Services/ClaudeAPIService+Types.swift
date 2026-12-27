import Foundation

// MARK: - API Response Types

extension ClaudeAPIService {
    /// Monthly spend cap read from a usage response (`extra_usage`, or the newer `spend` block).
    /// Amounts are in cents.
    struct ParsedSpend: Equatable {
        let usedCents: Double
        let limitCents: Double
        let currency: String
        let limitReached: Bool
    }

    struct UsageResponse: Codable {
        let usage: [UsagePeriod]

        struct UsagePeriod: Codable {
            let period: String
            let usageType: String
            let inputTokens: Int
            let outputTokens: Int
            let cacheCreationTokens: Int?
            let cacheReadTokens: Int?

            enum CodingKeys: String, CodingKey {
                case period
                case usageType = "usage_type"
                case inputTokens = "input_tokens"
                case outputTokens = "output_tokens"
                case cacheCreationTokens = "cache_creation_tokens"
                case cacheReadTokens = "cache_read_tokens"
            }
        }
    }

    struct AccountInfo: Codable {
        let uuid: String
        let name: String
        let capabilities: [String]
    }

    /// The organization to use when the user has not picked one.
    ///
    /// `current` is kept only if the signed-in account still belongs to it: an ID
    /// left over from a previous sign-in makes every usage request fail with
    /// 403 "Invalid authorization for organization" (#266). Otherwise an
    /// organization with claude.ai chat access is preferred over an API-only
    /// one, which has no usage endpoint, and the first one is the last resort.
    static func preferredOrganization(from organizations: [AccountInfo], current: String? = nil) -> AccountInfo? {
        if let current, let match = organizations.first(where: { $0.uuid == current }) {
            return match
        }
        return organizations.first(where: { $0.capabilities.contains("chat") }) ?? organizations.first
    }

    struct OverageSpendLimitResponse: Codable {
        let monthlyCreditLimit: Double?
        let currency: String?
        let usedCredits: Double?
        let isEnabled: Bool?

        enum CodingKeys: String, CodingKey {
            case monthlyCreditLimit = "monthly_credit_limit"
            case currency
            case usedCredits = "used_credits"
            case isEnabled = "is_enabled"
        }
    }

    struct OverageCreditGrantResponse: Codable {
        let remainingBalance: Double?
        let currency: String?
        let totalGranted: Double?

        enum CodingKeys: String, CodingKey {
            case remainingBalance = "remaining_balance"
            case currency
            case totalGranted = "total_granted"
        }
    }

    struct CurrentSpendResponse: Codable {
        let amount: Int
        let resetsAt: String

        enum CodingKeys: String, CodingKey {
            case amount
            case resetsAt = "resets_at"
        }
    }

    struct PrepaidCreditsResponse: Codable {
        let amount: Int
        let currency: String
        let autoReloadSettings: AutoReloadSettings?

        enum CodingKeys: String, CodingKey {
            case amount
            case currency
            case autoReloadSettings = "auto_reload_settings"
        }

        struct AutoReloadSettings: Codable {
            let enabled: Bool?
            let threshold: Int?
            let reloadAmount: Int?
        }
    }

    struct ConsoleOrganization: Codable {
        let id: Int
        let uuid: String
        let name: String
    }

    struct UsageCostResponse: Codable {
        let costs: [String: [UsageCostEntry]]?
        let webSearchCosts: [String: [UsageCostEntry]]?
        let codeExecutionCosts: [String: [UsageCostEntry]]?

        enum CodingKeys: String, CodingKey {
            case costs
            case webSearchCosts = "web_search_costs"
            case codeExecutionCosts = "code_execution_costs"
        }
    }

    struct UsageCostEntry: Codable {
        let workspaceId: String?
        let keyId: String?
        let keyName: String?
        let modelName: String?
        let total: Double?
        let tokenType: String?
        let usageType: String?

        enum CodingKeys: String, CodingKey {
            case workspaceId = "workspace_id"
            case keyId = "key_id"
            case keyName = "key_name"
            case modelName = "model_name"
            case total
            case tokenType = "token_type"
            case usageType = "usage_type"
        }

        var safeKeyId: String { keyId ?? "unknown" }
        var safeModelName: String { modelName ?? "Unknown" }
        var safeTotal: Double { total ?? 0 }
    }

    struct APIKeyInfo: Codable {
        let id: String?
        let name: String?
    }

    struct APIKeysResponse: Codable {
        let data: [APIKeyInfo]
    }

    enum APIError: Error, LocalizedError {
        case noSessionKey
        case invalidSessionKey
        case networkError(Error)
        case invalidResponse
        case unauthorized
        case serverError(statusCode: Int)

        var errorDescription: String? {
            switch self {
            case .noSessionKey:
                return "No session key found. Please configure your Claude session key."
            case .invalidSessionKey:
                return "Invalid session key format."
            case .networkError(let error):
                return "Network error: \(error.localizedDescription)"
            case .invalidResponse:
                return "Invalid response from Claude API."
            case .unauthorized:
                return "Unauthorized. Your session key may have expired."
            case .serverError(let code):
                return "Server error: HTTP \(code)"
            }
        }
    }
}
