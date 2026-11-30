import Foundation
import Testing
@testable import Pulse

@Suite("ProviderOverviewRail")
struct ProviderOverviewRailTests {
    @Test func groupsAccountsByProviderPreservingOrder() {
        let input: [ProviderID] = [
            .claude,
            .claudeConnected(uuid: "u1"),
            .codex,
            .codexAccount(slot: "s1"),
            .gemini,
            .cursor,
            .copilot,
        ]

        let groups = ProviderOverviewRail.grouped(input)
        #expect(groups.map(\.title) == ["Claude", "Codex", "Antigravity", "Cursor", "Copilot"])
        #expect(groups[0].providers == [.claude, .claudeConnected(uuid: "u1")])
        #expect(groups[1].providers == [.codex, .codexAccount(slot: "s1")])
        #expect(groups[2].providers == [.gemini])
        #expect(groups[3].providers == [.cursor])
        #expect(groups[4].providers == [.copilot])
    }

    @Test func neverDropsAccountsRegardlessOfCount() {
        let many: [ProviderID] = (0..<12).map { .claudeAccount(suffix: "acct-\($0)") } + [.gemini]
        let groups = ProviderOverviewRail.grouped(many)
        let flattened = groups.flatMap(\.providers)
        #expect(flattened.count == 13)
        #expect(flattened.contains(.gemini))
    }
}
