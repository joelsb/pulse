import Foundation
import Testing
@testable import Pulse

@Suite("Compact menu bar vertical-bar gauges & hover hit testing")
struct StatusBarCompactGaugeTests {

    @Test("Maps mouse X inside status item to exact account slot index")
    func hitTestsAccountSlots() {
        // padding 2, itemWidth 37, spacing 4 -> slots: [2..39), [43..80), [84..121)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 1, count: 3) == nil)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 3, count: 3) == 0)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 38, count: 3) == 0)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 44, count: 3) == 1)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 86, count: 3) == 2)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 130, count: 3) == nil)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 10, count: 0) == nil)
    }

    @Test("Computes slot center X for hover popover anchoring")
    func computesSlotCenterX() {
        #expect(StatusBarGaugeLayout.itemCenterX(at: 0) == 20.5)
        #expect(StatusBarGaugeLayout.itemCenterX(at: 1) == 61.5)
    }

    @Test("Extracts capital initial for multi-account badges")
    func extractsBadgeInitial() {
        #expect(StatusBarGaugeLayout.badgeInitial(name: "elara") == "E")
        #expect(StatusBarGaugeLayout.badgeInitial(name: "claudeAccount.elara") == "E")
        #expect(StatusBarGaugeLayout.badgeInitial(name: "") == nil)
    }

    @Test("Maps remaining fraction cleanly for both direction modes")
    func computesBarFillFraction() {
        #expect(abs(StatusBarGaugeLayout.fillFraction(utilization: 48, direction: .remaining) - 0.52) < 0.001)
        #expect(abs(StatusBarGaugeLayout.fillFraction(utilization: 48, direction: .used) - 0.48) < 0.001)
        #expect(StatusBarGaugeLayout.fillFraction(utilization: 120, direction: .remaining) == 0)
        #expect(StatusBarGaugeLayout.fillFraction(utilization: -5, direction: .remaining) == 1)
    }
}
