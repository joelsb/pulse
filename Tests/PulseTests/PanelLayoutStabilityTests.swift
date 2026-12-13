import AppKit
import SwiftUI
import Testing
@testable import Pulse

@Suite("Panel layout stability")
@MainActor
struct PanelLayoutStabilityTests {
    @Test func panelChromeDisablesHostingViewWindowSizingOptions() throws {
        let chrome = PanelChromeView(rootView: Text("Pulse"))
        let hosting: NSHostingView<Text> = try #require(Self.firstHostingView(in: chrome))
        #expect(hosting.sizingOptions == [])
    }

    private static func firstHostingView<Content: View>(in view: NSView) -> NSHostingView<Content>? {
        if let hosting = view as? NSHostingView<Content> { return hosting }
        for sub in view.subviews {
            if let found: NSHostingView<Content> = firstHostingView(in: sub) { return found }
        }
        return nil
    }
}
