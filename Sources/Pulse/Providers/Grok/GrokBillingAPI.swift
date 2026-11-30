import Foundation

/// Grok CLI (`grok`) billing & subscription API (`cli-chat-proxy.grok.com/v1`).
struct GrokBillingAPI: Sendable {
    static let billingURL = URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!
    static let userURL = URL(string: "https://cli-chat-proxy.grok.com/v1/user?include=subscription")!

    private let transport: any GrokTransport

    init(transport: any GrokTransport) {
        self.transport = transport
    }

    struct BillingConfig: Sendable, Equatable {
        var creditUsagePercent: Double?
        var periodType: String?
        var periodStart: Date?
        var periodEnd: Date?
        var monthlyLimit: Double?
        var monthlyUsed: Double?
        var isUnifiedBillingUser: Bool
    }

    struct UserInfo: Sendable, Equatable {
        var email: String?
        var subscriptionTier: String?
    }

    func fetchBilling(token: String) async throws -> BillingConfig {
        let data = try await get(url: Self.billingURL, token: token)
        return try Self.decodeBilling(data)
    }

    func fetchUser(token: String) async throws -> UserInfo {
        let data = try await get(url: Self.userURL, token: token)
        return Self.decodeUser(data)
    }

    private func get(url: URL, token: String) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("xai-grok-cli", forHTTPHeaderField: "x-grok-client-identifier")

        let (data, status) = try await transport.data(for: req)
        switch status {
        case 200..<300: return data
        case 401: throw ProviderFetchError.unauthorized
        case 429: throw ProviderFetchError.rateLimited(retryAfter: nil)
        case 403, 404: throw ProviderFetchError.dataUnavailable(description: "Grok billing API unavailable for this account")
        default: throw ProviderFetchError.http(status: status)
        }
    }

    // MARK: Pure parsing & derivation (tested)

    static func decodeBilling(_ data: Data) throws -> BillingConfig {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cfg = root["config"] as? [String: Any]
        else {
            throw ProviderFetchError.parsing(description: "Unexpected Grok billing response")
        }

        let period = cfg["currentPeriod"] as? [String: Any]
        let startStr = (period?["start"] as? String) ?? (cfg["billingPeriodStart"] as? String)
        let endStr = (period?["end"] as? String) ?? (cfg["billingPeriodEnd"] as? String)

        let limitDict = cfg["monthlyLimit"] as? [String: Any]
        let usedDict = cfg["used"] as? [String: Any]

        return BillingConfig(
            creditUsagePercent: numericValue(cfg["creditUsagePercent"]),
            periodType: period?["type"] as? String,
            periodStart: startStr.flatMap(parseISO),
            periodEnd: endStr.flatMap(parseISO),
            monthlyLimit: numericValue(limitDict?["val"]),
            monthlyUsed: numericValue(usedDict?["val"]),
            isUnifiedBillingUser: (cfg["isUnifiedBillingUser"] as? Bool) ?? false
        )
    }

    static func decodeUser(_ data: Data) -> UserInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return UserInfo()
        }
        return UserInfo(
            email: root["email"] as? String,
            subscriptionTier: root["subscriptionTier"] as? String
        )
    }

    static func primaryWindow(from config: BillingConfig) -> LimitWindow? {
        let utilization: Double
        if let pct = config.creditUsagePercent {
            utilization = max(0, min(100, pct))
        } else if let limit = config.monthlyLimit, limit > 0, let used = config.monthlyUsed {
            utilization = max(0, min(100, (used / limit) * 100))
        } else if config.isUnifiedBillingUser || config.periodType != nil {
            // Protobuf JSON omits 0.0 creditUsagePercent on fresh periods.
            utilization = 0
        } else {
            return nil
        }

        let (id, title, icon, fallbackDuration): (String, String, String, TimeInterval?) = switch config.periodType {
        case "USAGE_PERIOD_TYPE_WEEKLY": ("weekly", "Weekly", "calendar", 7 * 24 * 3600)
        case "USAGE_PERIOD_TYPE_MONTHLY": ("monthly", "Monthly", "calendar", 30 * 24 * 3600)
        case "USAGE_PERIOD_TYPE_DAILY": ("daily", "Daily", "gauge", 24 * 3600)
        default: ("usage", "Usage", "gauge", nil)
        }

        let duration: TimeInterval? = if let start = config.periodStart, let end = config.periodEnd, end > start {
            end.timeIntervalSince(start)
        } else {
            fallbackDuration
        }

        return LimitWindow(
            id: id,
            title: title,
            systemImage: icon,
            utilization: utilization,
            resetsAt: config.periodEnd,
            windowDuration: duration
        )
    }

    /// Formats `SuperGrokLite` -> `SuperGrok Lite`, `SuperGrokHeavy` -> `SuperGrok Heavy`.
    static func formatTier(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        for suffix in ["Lite", "Plus", "Heavy", "Pro", "Team", "Enterprise", "Free"] where raw.hasSuffix(suffix) && raw.count > suffix.count {
            let prefix = raw.dropLast(suffix.count)
            return "\(prefix) \(suffix)"
        }
        return raw
    }

    private static func numericValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String { return Double(s) }
        return nil
    }

    static func parseISO(_ string: String) -> Date? {
        if let date = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
        if let date = try? Date(string, strategy: .iso8601) { return date }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}
