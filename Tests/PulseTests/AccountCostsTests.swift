import Foundation
import Testing
@testable import Pulse

@Suite("AccountCosts")
struct AccountCostsTests {
    static let json = """
    {"version":1,"machines":{
     "mac":{"readAt":"2026-12-29T13:00:00Z","days":{
       "2026-12-29":{"anthropic":{"memory":1,"subagent":2,"main":4},"antigravity":{"main":0.5,"unpriced":2}},
       "2026-12-23":{"anthropic":{"memory":0,"subagent":0,"main":10}},
       "2026-12-22":{"anthropic":{"memory":0,"subagent":0,"main":100}},
       "2026-11-06":{"anthropic":{"memory":0,"subagent":0,"main":1000}}}},
     "omen":{"readAt":"2026-12-29T12:00:00Z","days":{"2026-12-29":{"anthropic":{"memory":0,"subagent":0,"main":8}}}}}}
    """
    static let now = ISO8601DateFormatter().date(from: "2026-12-29T13:30:00Z")!

    private func costs() throws -> AccountCosts {
        try AccountCosts(data: Data(Self.json.utf8))
    }

    @Test func addsMachinesAndSplitsByKind() throws {
        let today = try costs().cost(of: "anthropic", in: .today, now: Self.now)
        #expect(today == AccountCost(memory: 1, subagent: 2, main: 12))
        #expect(today.total == 15)
    }

    @Test func periodsCountTodayAndTheDaysBeforeIt() throws {
        let costs = try costs()
        #expect(costs.cost(of: "anthropic", in: .week, now: Self.now).total == 25)
        #expect(costs.cost(of: "anthropic", in: .month, now: Self.now).total == 125)
    }

    /// Before 7 Nov the pi keys belonged to other logins.
    @Test func allStartsWhenTheKeysGotTheirPresentLogins() throws {
        let costs = try costs()
        #expect(costs.cost(of: "anthropic", in: .all, now: Self.now).total == 125)
    }

    @Test func antigravityHasNoMemoryOrSubagentValue() throws {
        let cost = try costs().cost(of: "antigravity", in: .week, now: Self.now)
        #expect(cost == AccountCost(memory: nil, subagent: nil, main: 0.5, unpriced: 2))
        #expect(cost.total == 0.5)
    }

    @Test func anAccountWithoutUseCostsZero() throws {
        let costs = try costs()
        #expect(costs.cost(of: "openai-codex", in: .today, now: Self.now) == AccountCost(memory: 0, subagent: 0, main: 0))
        #expect(costs.cost(of: "antigravity", in: .today, now: Self.now).memory == nil)
    }

    @Test func namesTheMachinesNotReadForThreeHours() throws {
        let costs = try costs()
        #expect(costs.readNote(now: Self.now) == "Read 1h ago")
        #expect(costs.lateMachines(now: Self.now).isEmpty)
        let later = Self.now.addingTimeInterval(2 * 3600)
        #expect(costs.lateMachines(now: later) == ["omen"])
        #expect(costs.readNote(now: later) == "Not up to date: omen")
        let never = try AccountCosts(data: Data(#"{"version":1,"machines":{"omen":{"readAt":null,"days":{}}}}"#.utf8))
        #expect(never.lateMachines(now: Self.now) == ["omen"])
    }

    @Test func mapsKeysToRowsByLoginNeverByOrder() {
        let keys = AccountCosts.keys(
            claude: [.claude: "joel", .claudeConnected(uuid: "elara"): "elara"],
            codex: [.codex: "id-2", .codexAccount(slot: "s"): "id-1"],
            claudeKeys: ["anthropic": "elara", "anthropic-2": "joel"],
            codexKeys: ["openai-codex": "id-1", "openai-codex-2": "id-2"]
        )
        #expect(keys == [
            .claude: "anthropic-2", .claudeConnected(uuid: "elara"): "anthropic",
            .codex: "openai-codex-2", .codexAccount(slot: "s"): "openai-codex", .gemini: "antigravity",
        ])
    }

    @Test func groupsThousands() {
        #expect(Formatters.groupedMoney(1940.518) == "$1,940.52")
        #expect(Formatters.groupedMoney(0) == "$0.00")
    }
}
