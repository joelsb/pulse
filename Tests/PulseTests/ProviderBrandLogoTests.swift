import Testing
@testable import Pulse

@Suite("Provider brand logo family & floating account badges")
struct ProviderBrandLogoTests {

    @Test("Maps built-in and multi-account IDs to their brand family")
    func mapsProviderIDsToBrandFamily() {
        #expect(ProviderBrandFamily(providerID: .claude) == .claude)
        #expect(ProviderBrandFamily(providerID: .claudeAccount(suffix: "acct-1")) == .claude)
        #expect(ProviderBrandFamily(providerID: .claudeConnected(uuid: "conn-1")) == .claude)
        #expect(ProviderBrandFamily(providerID: .codex) == .codex)
        #expect(ProviderBrandFamily(providerID: .codexAccount(slot: "cdx-2")) == .codex)
        #expect(ProviderBrandFamily(providerID: .gemini) == .gemini)
        #expect(ProviderBrandFamily(providerID: .grok) == .grok)
        #expect(ProviderBrandFamily(providerID: .cursor) == .cursor)
        #expect(ProviderBrandFamily(providerID: .copilot) == .copilot)
    }

    @Test("Assigns 1 and 2 only to families with more than one account")
    func badgesAssignedOnlyToMultiAccountFamilies() {
        let c1 = ProviderID.claudeAccount(suffix: "j-dain")
        let c2 = ProviderID.claudeAccount(suffix: "e-dain")
        let x1 = ProviderID.codex
        let x2 = ProviderID.codexAccount(slot: "j-dain")
        let ordered: [ProviderID] = [c1, c2, x1, x2, .gemini, .grok]

        let badges = ProviderBrandBadge.accountBadges(for: ordered)

        #expect(badges[c1] == 1)
        #expect(badges[c2] == 2)
        #expect(badges[x1] == 1)
        #expect(badges[x2] == 2)
        #expect(badges[.gemini] == nil)
        #expect(badges[.grok] == nil)
    }

    @Test("Single account per provider gets no corner number")
    func singleAccountPerFamilyGetsNoBadge() {
        let ordered: [ProviderID] = [.claude, .codex, .gemini, .grok]
        let badges = ProviderBrandBadge.accountBadges(for: ordered)
        #expect(badges.isEmpty)
    }
}
