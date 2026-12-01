import Foundation
import Testing
@testable import Pulse

private actor InMemoryGeminiSecretStore: SecretStore {
    var items: [String: String] = [:]

    func read(service: String, account: String) async throws -> String {
        guard let v = items["\(service)::\(account)"] else {
            throw KeychainReader.Failure.itemNotFound
        }
        return v
    }

    func write(service: String, account: String, secret: String) async throws {
        items["\(service)::\(account)"] = secret
    }

    func delete(service: String, account: String) async throws {
        items.removeValue(forKey: "\(service)::\(account)")
    }

    func exists(service: String, account: String) async throws -> Bool {
        items["\(service)::\(account)"] != nil
    }
}

@Suite("Antigravity multi-account (GeminiAccounts)")
struct GeminiAccountsTests {

    @Test("Registry splices extra Antigravity accounts right after .gemini")
    func registryOrdering() {
        let ordered = ProviderRegistry.ordered(
            claudeAccounts: [.claude],
            codexAccounts: [],
            geminiAccounts: [.geminiAccount(slot: "gemini-abc")]
        )
        let idx = ordered.firstIndex(of: .gemini)!
        #expect(ordered[idx + 1] == .geminiAccount(slot: "gemini-abc"))
        #expect(ProviderID.geminiAccount(slot: "gemini-abc").isGeminiAccount)
        #expect(ProviderID.geminiAccount(slot: "gemini-abc").isGeminiFamily)
        #expect(ProviderID.geminiAccount(slot: "gemini-abc").isConnectedAccount)
    }

    @Test("Extracts email from Google OIDC id_token JWT payload")
    func extractsEmailFromIDToken() {
        let payload = Data(#"{"email":"joel@datainnovation.io","sub":"123"}"#.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let jwt = "eyJhbGciOiJSUzI1NiJ9.\(payload).sig"
        #expect(GeminiOAuthSignInClient.extractEmail(fromIDToken: jwt) == "joel@datainnovation.io")
        #expect(GeminiOAuthSignInClient.extractEmail(fromIDToken: "not-a-jwt") == nil)
    }

    @Test("Adds new account, rejects duplicate, and supports disconnect + remove")
    func lifecycle() async throws {
        let suiteName = "pulse.gemini.accounts.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let secrets = InMemoryGeminiSecretStore()
        let accounts = GeminiAccounts(
            index: GeminiAccountIndex(defaults: defaults),
            secrets: secrets,
            primaryEmails: { ["joelsb2001@gmail.com"] },
            verifyAccessToken: { _ in true }
        )

        // Duplicate against primary is rejected without persisting
        let dupPrimary = try await accounts.add(signIn: {
            GeminiOAuthSignInClient.TokenPair(
                accessToken: "a1",
                refreshToken: "r1",
                email: "joelsb2001@gmail.com",
                expiresAt: Date().addingTimeInterval(3600)
            )
        })
        #expect(dupPrimary == .duplicate(label: "jo…@gmail.com"))
        #expect(await accounts.entries().isEmpty)

        // Distinct work account succeeds
        let added = try await accounts.add(signIn: {
            GeminiOAuthSignInClient.TokenPair(
                accessToken: "a2",
                refreshToken: "r2",
                email: "joel@datainnovation.io",
                expiresAt: Date().addingTimeInterval(3600)
            )
        })
        #expect(added == .added(label: "jo…@datainnovation.io"))
        let entries = await accounts.entries()
        #expect(entries.count == 1)
        let slot = entries[0].slot

        // Duplicate against already-added extra account is rejected
        let dupExtra = try await accounts.add(signIn: {
            GeminiOAuthSignInClient.TokenPair(
                accessToken: "a3",
                refreshToken: "r3",
                email: "joel@datainnovation.io",
                expiresAt: Date().addingTimeInterval(3600)
            )
        })
        #expect(dupExtra == .duplicate(label: "jo…@datainnovation.io"))

        // Disconnect then remove
        await accounts.disconnect(slot: slot)
        #expect(await accounts.isDisconnected(slot: slot))
        try await accounts.remove(slot: slot)
        #expect(await accounts.entries().isEmpty)
    }
}
