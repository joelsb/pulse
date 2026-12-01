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

    @Test func paceMarkerReflectsElapsedWindowAndSetting() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        // 5h window with 2h remaining -> 60% elapsed
        let fiveHour = LimitWindow(
            id: "five_hour",
            title: "5-Hour Session",
            systemImage: "clock",
            utilization: 40,
            resetsAt: now.addingTimeInterval(2 * 3600),
            windowDuration: 5 * 3600
        )
        let weekly = LimitWindow(
            id: "seven_day",
            title: "Weekly Limit",
            systemImage: "calendar",
            utilization: 50,
            resetsAt: now.addingTimeInterval(3.5 * 86400),
            windowDuration: 7 * 86400
        )
        let noClock = LimitWindow(
            id: "spend",
            title: "Spend",
            systemImage: "dollarsign",
            utilization: 20
        )

        let m5h = ProviderOverviewRail.paceMarker(for: fiveHour, showPaceMarker: true, now: now)
        #expect(m5h != nil && abs(m5h! - 0.6) < 0.001)
        let mWeekly = ProviderOverviewRail.paceMarker(for: weekly, showPaceMarker: true, now: now)
        #expect(mWeekly != nil && abs(mWeekly! - 0.5) < 0.001)
        #expect(ProviderOverviewRail.paceMarker(for: fiveHour, showPaceMarker: false, now: now) == nil)
        #expect(ProviderOverviewRail.paceMarker(for: noClock, showPaceMarker: true, now: now) == nil)
    }
}
