import Foundation

// MARK: - Transport

/// Minimal POST transport for the Gemini engine, injectable so tests never
/// touch the network. Core's `HTTPClient` folds non-2xx statuses into thrown
/// errors and discards the response body; the Gemini flows need both intact
/// to map Google-specific failures (400 `invalid_grant` → signed out,
/// 403/404 on the quota RPCs → quota API unavailable).
protocol GeminiTransport: Sendable {
    /// Throws `ProviderFetchError.network` for transport-level failures only;
    /// HTTP error statuses are returned, not thrown.
    func post(_ request: URLRequest) async throws -> (status: Int, body: Data)
}

/// Live implementation. Session configuration mirrors Core's `HTTPClient`:
/// ephemeral, cookies and caching disabled.
struct GeminiURLSessionTransport: GeminiTransport {
    private let session: URLSession

    init(timeout: TimeInterval = 15) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    func post(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ProviderFetchError.network(description: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ProviderFetchError.network(description: "Non-HTTP response")
        }
        return (http.statusCode, data)
    }
}

// MARK: - Quota API

/// Google Antigravity / Code Assist private API (`daily-cloudcode-pa`).
/// All calls are POST with `Authorization: Bearer` + JSON bodies; the method
/// name follows a colon (`.../v1internal:loadCodeAssist`).
struct GeminiQuotaAPI: Sendable {
    static let loadCodeAssistURL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!
    static let retrieveUserQuotaURL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!
    static let windowDuration: TimeInterval = 5 * 3600
    static let weeklyWindowDuration: TimeInterval = 7 * 24 * 3600

    /// One TSV row returned by `agy -p /usage`.
    struct UsageSummaryBucket: Sendable, Equatable {
        var group: String
        var label: String
        var remainingPercent: Double
        var resetsAt: Date?

        var isWeekly: Bool { label.localizedCaseInsensitiveContains("weekly") }
        var isFiveHour: Bool {
            label.localizedCaseInsensitiveContains("five hour")
                || label.localizedCaseInsensitiveContains("5-hour")
                || label.localizedCaseInsensitiveContains("5h")
        }
    }

    private let transport: any GeminiTransport

    init(transport: any GeminiTransport) {
        self.transport = transport
    }

    // MARK: Response shapes

    /// Tier + project discovery (`v1internal:loadCodeAssist`).
    struct LoadCodeAssist: Sendable, Equatable {
        /// `currentTier.id`: "free-tier" | "standard-tier" | "legacy-tier" | …
        var tierID: String?
        /// `paidTier.name`: e.g. "Google AI Pro" (preferred over `currentTier.id`).
        var paidTierName: String?
        /// `cloudaicompanionProject` — required for the quota RPC.
        var project: String?
    }

    /// One entry of `retrieveUserQuota.buckets` (one per model × token type).
    struct QuotaBucket: Sendable, Equatable {
        /// int64-as-string, e.g. "950".
        var remainingAmount: String?
        /// Fraction REMAINING, 0…1 (not used).
        var remainingFraction: Double?
        /// RFC3339 timestamp — the authoritative reset clock per bucket.
        var resetTime: String?
        var tokenType: String?
        var modelId: String?

        init(
            remainingAmount: String? = nil,
            remainingFraction: Double? = nil,
            resetTime: String? = nil,
            tokenType: String? = nil,
            modelId: String? = nil
        ) {
            self.remainingAmount = remainingAmount
            self.remainingFraction = remainingFraction
            self.resetTime = resetTime
            self.tokenType = tokenType
            self.modelId = modelId
        }
    }

    // MARK: RPCs

    func loadCodeAssist(token: String) async throws -> LoadCodeAssist {
        let body = Data(#"{"metadata":{"ideType":"ANTIGRAVITY"}}"#.utf8)
        let data = try await post(Self.loadCodeAssistURL, body: body, token: token)
        return Self.parseLoadCodeAssist(data)
    }

    func retrieveUserQuota(token: String, project: String) async throws -> [QuotaBucket] {
        let body = (try? JSONEncoder().encode(["project": project])) ?? Data("{}".utf8)
        let data = try await post(Self.retrieveUserQuotaURL, body: body, token: token)
        return Self.parseQuotaBuckets(data)
    }

    private func post(_ url: URL, body: Data, token: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("antigravity/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = body

        let (status, responseBody) = try await transport.post(request)
        switch status {
        case 200...299:
            return responseBody
        case 401:
            throw ProviderFetchError.unauthorized
        case 403, 404:
            throw ProviderFetchError.dataUnavailable(description: "Gemini quota API unavailable for this account")
        default:
            throw ProviderFetchError.http(status: status)
        }
    }

    // MARK: Tolerant parsing (pure, tested)

    static func parseLoadCodeAssist(_ data: Data) -> LoadCodeAssist {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return LoadCodeAssist(tierID: nil, paidTierName: nil, project: nil)
        }
        let tierID = (root["currentTier"] as? [String: Any])?["id"] as? String
        let paidTierName = (root["paidTier"] as? [String: Any])?["name"] as? String
        var project = root["cloudaicompanionProject"] as? String
        if project == nil, let object = root["cloudaicompanionProject"] as? [String: Any] {
            project = (object["id"] as? String) ?? (object["projectId"] as? String)
        }
        return LoadCodeAssist(
            tierID: (tierID?.isEmpty == false) ? tierID : nil,
            paidTierName: (paidTierName?.isEmpty == false) ? paidTierName : nil,
            project: (project?.isEmpty == false) ? project : nil
        )
    }

    static func parseQuotaBuckets(_ data: Data) -> [QuotaBucket] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawBuckets = root["buckets"] as? [Any]
        else { return [] }

        return rawBuckets.compactMap { element in
            guard let dict = element as? [String: Any] else { return nil }
            let fraction = (dict["remainingFraction"] as? Double)
                ?? (dict["remainingFraction"] as? String).flatMap(Double.init)
            let amount = (dict["remainingAmount"] as? String)
                ?? (dict["remainingAmount"] as? Int).map(String.init)
            return QuotaBucket(
                remainingAmount: amount,
                remainingFraction: fraction,
                resetTime: dict["resetTime"] as? String,
                tokenType: dict["tokenType"] as? String,
                modelId: dict["modelId"] as? String
            )
        }
    }

    // MARK: Derivation (pure, tested)

    /// Groups buckets by model, keeps the LOWEST remaining fraction per model
    /// (utilization = (1 − fraction) × 100), skips internal placeholder IDs
    /// (`chat_*`, `tab_*`), and sorts worst first.
    static func quotaWindows(from buckets: [QuotaBucket]) -> [LimitWindow] {
        var worstPerModel: [String: (fraction: Double, resetTime: String?)] = [:]
        for bucket in buckets {
            guard let model = bucket.modelId, !model.isEmpty,
                  !model.hasPrefix("chat_"), !model.hasPrefix("tab_"),
                  let fraction = bucket.remainingFraction
            else { continue }
            if let existing = worstPerModel[model], existing.fraction <= fraction { continue }
            worstPerModel[model] = (fraction, bucket.resetTime)
        }

        return worstPerModel
            .map { model, info in
                LimitWindow(
                    id: "quota.\(model)",
                    title: ModelNames.display(model),
                    systemImage: "sparkle",
                    utilization: max(0, min(1, 1 - info.fraction)) * 100,
                    resetsAt: info.resetTime.flatMap(Self.parseISO),
                    windowDuration: Self.windowDuration
                )
            }
            .sorted {
                if $0.utilization != $1.utilization { return $0.utilization > $1.utilization }
                return $0.id < $1.id
            }
    }

    static func tierLabel(id: String?, isWorkspace: Bool) -> String? {
        let base: String? = switch id {
        case "free-tier": "Free"
        case "standard-tier": "Paid"
        case "legacy-tier": "Legacy"
        case .some(let other): other.replacingOccurrences(of: "-", with: " ").capitalized
        case nil: nil
        }
        guard let base else { return isWorkspace ? "Workspace" : nil }
        return isWorkspace ? "\(base) (Workspace)" : base
    }

    /// Parses TSV output from `agy -p /usage`:
    /// `<group>\t<label>\t<percent>%\t<iso8601>`.
    /// Drops Unix-epoch sentinel timestamps (`1970-01-01T00:00:00Z`) that `agy`
    /// emits for untouched 100% pools.
    static func parseUsageSummary(_ output: String) -> [UsageSummaryBucket] {
        output
            .split(whereSeparator: \.isNewline)
            .compactMap { rawLine -> UsageSummaryBucket? in
                let cols = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard cols.count >= 3, !cols[0].isEmpty, !cols[1].isEmpty else { return nil }
                let pctString = cols[2].replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
                guard let remaining = Double(pctString), remaining.isFinite else { return nil }
                let parsedDate = cols.count >= 4 ? parseISO(cols[3]) : nil
                let resetsAt = parsedDate.flatMap { $0.timeIntervalSince1970 > 86_400 ? $0 : nil }
                return UsageSummaryBucket(
                    group: cols[0],
                    label: cols[1],
                    remainingPercent: max(0, min(100, remaining)),
                    resetsAt: resetsAt
                )
            }
    }

    /// Maps `agy -p /usage` buckets into Pulse's primary (5h), secondary
    /// (Weekly), and extra (other model groups such as Claude & GPT) windows.
    static func summaryWindows(
        from buckets: [UsageSummaryBucket]
    ) -> (primary: LimitWindow?, secondary: LimitWindow?, extras: [LimitWindow]) {
        guard !buckets.isEmpty else { return (nil, nil, []) }

        let primaryGroup = buckets.first(where: { $0.group.localizedCaseInsensitiveContains("gemini") })?.group
            ?? buckets[0].group

        var primary: LimitWindow?
        var secondary: LimitWindow?
        var extras: [LimitWindow] = []

        for bucket in buckets {
            let utilization = max(0, min(100, 100 - bucket.remainingPercent))
            let duration: TimeInterval? = bucket.isWeekly
                ? weeklyWindowDuration
                : (bucket.isFiveHour ? windowDuration : nil)

            if bucket.group == primaryGroup {
                if bucket.isFiveHour, primary == nil {
                    primary = LimitWindow(
                        id: "session",
                        title: "5-Hour Session",
                        systemImage: "gauge",
                        utilization: utilization,
                        resetsAt: bucket.resetsAt,
                        windowDuration: duration,
                        detail: bucket.group
                    )
                    continue
                }
                if bucket.isWeekly, secondary == nil {
                    secondary = LimitWindow(
                        id: "weekly",
                        title: "Weekly",
                        systemImage: "calendar",
                        utilization: utilization,
                        resetsAt: bucket.resetsAt,
                        windowDuration: duration,
                        detail: bucket.group
                    )
                    continue
                }
            }

            let slug = bucket.group.lowercased()
                .replacingOccurrences(of: " ", with: "-")
            let suffix = bucket.isWeekly ? "weekly" : (bucket.isFiveHour ? "5h" : "quota")
            let shortWindow = bucket.isWeekly ? "Weekly" : (bucket.isFiveHour ? "5h" : bucket.label)
            extras.append(LimitWindow(
                id: "summary.\(slug).\(suffix)",
                title: "\(bucket.group) (\(shortWindow))",
                systemImage: bucket.isWeekly ? "calendar" : "gauge",
                utilization: utilization,
                resetsAt: bucket.resetsAt,
                windowDuration: duration
            ))
        }

        return (primary, secondary, extras)
    }

    /// RFC3339/ISO-8601 with or without fractional seconds.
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
