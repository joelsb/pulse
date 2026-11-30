import Foundation

/// Grok usage via xAI CLI's (`grok`) `cli-chat-proxy.grok.com/v1/billing` API,
/// authenticated with `~/.grok/auth.json`.
actor GrokProvider: UsageProvider {
    private static let setupHintText = "Run `grok login` to start tracking."

    nonisolated let id: ProviderID = .grok
    nonisolated let descriptor = ProviderDescriptor(
        id: .grok,
        name: "Grok",
        shortCode: "GRK",
        appBundleID: nil,
        webURL: URL(string: "https://grok.com")!,
        setupHint: GrokProvider.setupHintText
    )

    private let auth: GrokAuth
    private let api: GrokBillingAPI

    init(
        transport: any GrokTransport = GrokURLSessionTransport(),
        grokDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok")
    ) {
        self.auth = GrokAuth(
            grokDirectory: grokDirectory,
            transport: transport,
            setupHint: GrokProvider.setupHintText
        )
        self.api = GrokBillingAPI(transport: transport)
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
        async let billingTask = api.fetchBilling(token: token)
        async let userTask = try? api.fetchUser(token: token)

        let billing = try await billingTask
        let user = await userTask

        var snapshot = UsageSnapshot(providerID: .grok)
        snapshot.plan = GrokBillingAPI.formatTier(user?.subscriptionTier)
        let fallbackEmail = await auth.accountLabel()
        snapshot.accountLabel = user?.email ?? fallbackEmail

        if let window = GrokBillingAPI.primaryWindow(from: billing) {
            if window.id == "weekly" || window.id == "monthly" {
                snapshot.secondary = window
            } else {
                snapshot.primary = window
            }
        } else {
            snapshot.statusNotes.append("No usage data yet")
        }
        return snapshot
    }
}
