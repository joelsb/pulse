import Foundation
import Testing
@testable import Pulse

@Suite("Compact menu bar split-shard gauges & hover hit testing")
struct StatusBarCompactGaugeTests {

    @Test("Maps mouse X inside status item to exact account slot index")
    func hitTestsAccountSlots() {
        // padding 5, itemWidth 22, spacing 5 -> slots: [5..27), [32..54), [59..81)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 2, count: 3) == nil)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 6, count: 3) == 0)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 26, count: 3) == 0)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 33, count: 3) == 1)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 60, count: 3) == 2)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 90, count: 3) == nil)
        #expect(StatusBarGaugeLayout.hoveredIndex(atX: 10, count: 0) == nil)
    }

    @Test("Computes slot center X for hover popover anchoring")
    func computesSlotCenterX() {
        #expect(StatusBarGaugeLayout.itemCenterX(at: 0) == 16)
        #expect(StatusBarGaugeLayout.itemCenterX(at: 1) == 43)
    }

    @Test("Maps remaining fraction cleanly for both direction modes")
    func computesArcFillFraction() {
        // 48% utilized -> 52% remaining
        #expect(abs(StatusBarGaugeLayout.fillFraction(utilization: 48, direction: .remaining) - 0.52) < 0.001)
        #expect(abs(StatusBarGaugeLayout.fillFraction(utilization: 48, direction: .used) - 0.48) < 0.001)
        // Clamped to 0...1
        #expect(StatusBarGaugeLayout.fillFraction(utilization: 120, direction: .remaining) == 0)
        #expect(StatusBarGaugeLayout.fillFraction(utilization: -5, direction: .remaining) == 1)
    }

    @Test("Account badge shows the capital first letter of the account name")
    func badgeShowsCapitalInitial() {
        #expect(StatusBarGaugeLayout.badgeInitial(name: "elara") == "E")
        #expect(StatusBarGaugeLayout.badgeInitial(name: "dain") == "D")
        #expect(StatusBarGaugeLayout.badgeInitial(name: "personal") == "P")
        #expect(StatusBarGaugeLayout.badgeInitial(name: "claudeAccount.elara") == "E")
        #expect(StatusBarGaugeLayout.badgeInitial(name: "") == nil)
    }

    @Test("Arcs stop above the 6 o'clock badge instead of running under it")
    func arcsClearBadge() {
        let r = StatusBarGaugeLayout.arcRadius
        let theta = StatusBarGaugeLayout.badgeArcGapDegrees * Double.pi / 180
        // arc start point, with 6 o'clock = (0, +r) and y growing downwards
        let x = r * CGFloat(sin(theta)), y = r * CGFloat(cos(theta))
        let dy = y - StatusBarGaugeLayout.badgeOffsetY
        let distance = (x * x + dy * dy).squareRoot()
        let needed = StatusBarGaugeLayout.badgeDiameter / 2 + StatusBarGaugeLayout.arcLineWidth / 2
        #expect(distance - needed >= 1.0)
        #expect(StatusBarGaugeLayout.badgeFontSize >= 8)
    }
}
