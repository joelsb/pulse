import Foundation
import Testing
@testable import Pulse

private struct GrokStubTransport: GrokTransport {
    let handler: @Sendable (URLRequest) async throws -> (Data, Int)

    func data(for request: URLRequest) async throws -> (Data, Int) {
        try await handler(request)
    }
}

private func makeAuthJSON(
    key: String = "tok-123",
    email: String = "joel@datainnovation.io",
    expiresAt: String = "2099-01-01T00:00:00Z",
    refreshToken: String? = "ref-456",
    issuer: String = "https://auth.x.ai",
    clientID: String = "client-abc"
) -> Data {
    var entry: [String: Any] = [
        "key": key,
        "auth_mode": "oidc",
        "email": email,
        "expires_at": expiresAt,
        "oidc_issuer": issuer,
        "oidc_client_id": clientID,
    ]
    if let refreshToken { entry["refresh_token"] = refreshToken }
    return try! JSONSerialization.data(withJSONObject: ["\(issuer)::user-1": entry])
}

@Suite("Grok auth & billing")
struct GrokProviderTests {
    @Test func parseAuthExtractsTokenEmailAndOIDC() throws {
        let cred = try GrokAuth.parseAuthJSON(makeAuthJSON())
        #expect(cred.accessToken == "tok-123")
        #expect(cred.email == "joel@datainnovation.io")
        #expect(cred.refreshToken == "ref-456")
        #expect(cred.oidcIssuer == "https://auth.x.ai")
        #expect(cred.oidcClientID == "client-abc")
    }

    @Test func formatSubscriptionTierSplitsCamelCase() {
        #expect(GrokBillingAPI.formatTier("SuperGrokLite") == "SuperGrok Lite")
        #expect(GrokBillingAPI.formatTier("SuperGrokHeavy") == "SuperGrok Heavy")
        #expect(GrokBillingAPI.formatTier("SuperGrok") == "SuperGrok")
        #expect(GrokBillingAPI.formatTier(nil) == nil)
    }

    @Test func fetchPopulatesWeeklyWindowPlanAndEmail() async throws {
        let billingJSON = Data(#"""
        {
          "config": {
            "creditUsagePercent": 34.5,
            "currentPeriod": {
              "type": "USAGE_PERIOD_TYPE_WEEKLY",
              "start": "2026-11-24T22:08:24.885+00:00",
              "end": "2026-12-01T22:08:24.885+00:00"
            },
            "isUnifiedBillingUser": true
          }
        }
        """#.utf8)
        let userJSON = Data(#"{"email":"joel@datainnovation.io","subscriptionTier":"SuperGrokLite"}"#.utf8)

        let transport = GrokStubTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("/billing") { return (billingJSON, 200) }
            if url.contains("/user") { return (userJSON, 200) }
            return (Data(), 404)
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try makeAuthJSON().write(to: dir.appendingPathComponent("auth.json"))

        let provider = GrokProvider(transport: transport, grokDirectory: dir)
        let snapshot = try await provider.fetch()
        #expect(snapshot.providerID == .grok)
        #expect(snapshot.plan == "SuperGrok Lite")
        #expect(snapshot.accountLabel == "joel@datainnovation.io")
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.title == "Weekly")
        #expect(snapshot.secondary?.utilization == 34.5)
        #expect(snapshot.secondary?.windowDuration == 7 * 24 * 3600)
        #expect(snapshot.secondary?.resetsAt != nil)
    }

    @Test func omittedCreditUsagePercentDefaultsToZeroForUnifiedBilling() async throws {
        let billingJSON = Data(#"""
        {
          "config": {
            "currentPeriod": {
              "type": "USAGE_PERIOD_TYPE_WEEKLY",
              "start": "2026-11-24T22:08:24.885+00:00",
              "end": "2026-12-01T22:08:24.885+00:00"
            },
            "isUnifiedBillingUser": true
          }
        }
        """#.utf8)
        let config = try GrokBillingAPI.decodeBilling(billingJSON)
        let window = GrokBillingAPI.primaryWindow(from: config)
        #expect(window?.title == "Weekly")
        #expect(window?.utilization == 0)
    }

    @Test func expiredTokenRefreshesViaOIDCInMemory() async throws {
        let tokenJSON = Data(#"{"access_token":"fresh-tok","expires_in":3600}"#.utf8)
        let billingJSON = Data(#"{"config":{"creditUsagePercent":12,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-11-24T00:00:00Z","end":"2026-12-01T00:00:00Z"}}}"#.utf8)
        let userJSON = Data(#"{"email":"joel@datainnovation.io","subscriptionTier":"SuperGrok"}"#.utf8)

        let transport = GrokStubTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("/oauth2/token") { return (tokenJSON, 200) }
            if req.value(forHTTPHeaderField: "Authorization") != "Bearer fresh-tok" {
                return (Data(), 401)
            }
            if url.contains("/billing") { return (billingJSON, 200) }
            return (userJSON, 200)
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try makeAuthJSON(key: "stale-tok", expiresAt: "2020-01-01T00:00:00Z").write(to: dir.appendingPathComponent("auth.json"))

        let provider = GrokProvider(transport: transport, grokDirectory: dir)
        let snapshot = try await provider.fetch()
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.utilization == 12)
    }
}
