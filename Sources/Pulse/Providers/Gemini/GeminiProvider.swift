import Foundation

/// Gemini / Antigravity quota via Google's `daily-cloudcode-pa` private API,
/// authenticated with Antigravity CLI's (`agy`) Keychain session.
/// Quota-only by design: exposes per-model rolling 5h quotas, plan, and account.
actor GeminiProvider: UsageProvider {
    private static let setupHintText = "Run `agy` and sign in with Google to start tracking."

    nonisolated let id: ProviderID = .gemini
    nonisolated let descriptor = ProviderDescriptor(
        id: .gemini,
        name: "Gemini",
        shortCode: "GEM",
        appBundleID: nil,
        webURL: URL(string: "https://antigravity.google.com/u/1/")!,
        setupHint: GeminiProvider.setupHintText
    )

    private let auth: GeminiAuth
    private let api: GeminiQuotaAPI

    init(
        transport: any GeminiTransport = GeminiURLSessionTransport(),
        keychainExists: (@Sendable () async -> Bool)? = nil,
        readKeychain: (@Sendable () async throws -> String)? = nil,
        oauthClients: [GeminiOAuthClient]? = nil
    ) {
        self.auth = GeminiAuth(
            transport: transport,
            setupHint: GeminiProvider.setupHintText,
            keychainExists: keychainExists,
            readKeychain: readKeychain,
            oauthClients: oauthClients
        )
        self.api = GeminiQuotaAPI(transport: transport)
    }

    func probeConnection() async -> ProviderConnection {
        await auth.probe()
    }

    func fetch() async throws -> UsageSnapshot {
        do {
            return try await fetchOnce()
        } catch ProviderFetchError.unauthorized {
            await auth.invalidate()
            return try await fetchOnce()
        }
    }

    private func fetchOnce() async throws -> UsageSnapshot {
        let token = try await auth.accessToken()
        let assist = try await api.loadCodeAssist(token: token)

        var snapshot = UsageSnapshot(providerID: .gemini)
        snapshot.plan = assist.paidTierName ?? GeminiQuotaAPI.tierLabel(id: assist.tierID, isWorkspace: false)
        snapshot.accountLabel = await auth.accountLabel()

        guard let project = assist.project else {
            snapshot.statusNotes.append("No project provisioned yet — run an Antigravity prompt first")
            return snapshot
        }

        let buckets = try await api.retrieveUserQuota(token: token, project: project)
        var windows = GeminiQuotaAPI.quotaWindows(from: buckets)

        guard !windows.isEmpty else {
            snapshot.statusNotes.append("No quota data yet")
            return snapshot
        }

        let worst = windows.removeFirst()
        snapshot.primary = LimitWindow(
            id: "quota",
            title: "Quota",
            systemImage: "gauge",
            utilization: worst.utilization,
            resetsAt: worst.resetsAt,
            windowDuration: worst.windowDuration,
            detail: worst.title
        )
        snapshot.extraWindows = windows
        return snapshot
    }
}
