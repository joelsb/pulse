import AppKit
import SwiftUI

/// AppKit side of the click-through trick: the hosting view never wins hit
/// testing, so the status bar button receives every click while SwiftUI
/// renders the rich full-color label above it.
private final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Tracks pointer movement over `statusItem.button` without interfering with
/// clicks so hovering any compact account gauge shows its exact 5h & weekly %.
@MainActor
private final class StatusBarHoverTracker: NSObject {
    var onMove: ((NSPoint) -> Void)?
    var onExit: (() -> Void)?

    @objc func mouseEntered(with event: NSEvent) {
        onMove?(event.locationInWindow)
    }

    @objc func mouseMoved(with event: NSEvent) {
        onMove?(event.locationInWindow)
    }

    @objc func mouseExited(with event: NSEvent) {
        onExit?()
    }
}

@MainActor
final class StatusItemController {
    private let environment: AppEnvironment
    private let statusItem: NSStatusItem
    private let panelController: PanelController
    private let settingsController: SettingsWindowController
    private let breakdownController: BreakdownWindowController
    private let hoverTracker = StatusBarHoverTracker()
    private var hoverPanel: NSPanel?
    private var hoveredProviderID: ProviderID?

    init(environment: AppEnvironment) {
        self.environment = environment
        self.settingsController = SettingsWindowController(environment: environment)
        self.breakdownController = BreakdownWindowController(environment: environment)
        self.panelController = PanelController(environment: environment)
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        panelController.openSettings = { [weak self] in self?.showSettings() }
        panelController.openBreakdown = { [weak self] in self?.showBreakdown() }

        configureButton()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }

        let descriptors = Dictionary(
            uniqueKeysWithValues: environment.providers.map { ($0.id, $0.descriptor) }
        )
        let label = StatusBarLabelView(
            store: environment.store,
            settings: environment.settings,
            descriptors: descriptors,
            onWidthChange: { [weak self] width in self?.updateLength(width) },
            name: { [environment] id in environment.displayName(for: id) },
            onTooltipChange: { [weak button] tip in button?.toolTip = tip }
        )
        let hostingView = ClickThroughHostingView(rootView: label)
        hostingView.sizingOptions = .intrinsicContentSize
        hostingView.translatesAutoresizingMaskIntoConstraints = false

        button.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            hostingView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
        ])
        updateLength(hostingView.fittingSize.width)

        button.target = self
        button.action = #selector(didClickStatusItem)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        hoverTracker.onMove = { [weak self] point in self?.handleHoverMove(windowPoint: point) }
        hoverTracker.onExit = { [weak self] in self?.hideHoverPill() }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: hoverTracker,
            userInfo: nil
        )
        button.addTrackingArea(area)
    }

    private func handleHoverMove(windowPoint: NSPoint) {
        guard let button = statusItem.button,
              let window = button.window,
              environment.settings.menuBarStyle != .icon
        else {
            hideHoverPill()
            return
        }
        let shown = StatusBarLabelView.menuBarAccounts(
            selected: environment.settings.visibleMenuBarProviders,
            store: environment.store,
            showIdle: environment.settings.showIdleAccounts
        )
        let localPoint = button.convert(windowPoint, from: nil)
        guard let index = StatusBarGaugeLayout.hoveredIndex(atX: localPoint.x, count: shown.count) else {
            hideHoverPill()
            return
        }
        let providerID = shown[index]
        let anchorX = StatusBarGaugeLayout.itemCenterX(at: index)
        let buttonAnchor = NSPoint(x: anchorX, y: 0)
        let windowAnchor = button.convert(buttonAnchor, to: nil)
        let screenAnchor = window.convertPoint(toScreen: windowAnchor)
        showHoverPill(for: providerID, anchorScreenPoint: screenAnchor)
    }

    private func showHoverPill(for id: ProviderID, anchorScreenPoint: NSPoint) {
        let content = StatusBarHoverPillView(
            name: environment.displayName(for: id),
            record: environment.store.record(for: id),
            direction: environment.settings.gaugeDirection
        )
        let panel: NSPanel
        if let existing = hoverPanel {
            panel = existing
            if let hosting = existing.contentView as? NSHostingView<StatusBarHoverPillView> {
                hosting.rootView = content
            } else {
                let hosting = NSHostingView(rootView: content)
                hosting.sizingOptions = .intrinsicContentSize
                panel.contentView = hosting
            }
        } else {
            let p = NSPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let hosting = NSHostingView(rootView: content)
            hosting.sizingOptions = .intrinsicContentSize
            p.contentView = hosting
            hoverPanel = p
            panel = p
        }

        let size = panel.contentView?.fittingSize ?? CGSize(width: 160, height: 28)
        let screenFrame = NSScreen.screens.first(where: { $0.frame.contains(anchorScreenPoint) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var x = anchorScreenPoint.x - size.width * 0.5
        x = min(max(x, screenFrame.minX + 6), screenFrame.maxX - size.width - 6)
        let y = anchorScreenPoint.y - size.height - 6
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
        if hoveredProviderID != id || !panel.isVisible {
            panel.orderFront(nil)
            hoveredProviderID = id
        }
    }

    private func hideHoverPill() {
        hoveredProviderID = nil
        hoverPanel?.orderOut(nil)
    }

    /// The status button derives its width from its own cell (empty here), so
    /// the item length must track the hosted label's measured width.
    private func updateLength(_ width: CGFloat) {
        guard width > 0 else { return }
        let length = width.rounded(.up)
        if abs(statusItem.length - length) > 0.5 {
            statusItem.length = length
        }
    }

    /// Debug hook (`--show-panel` launch argument) so the panel can be opened
    /// without a click, e.g. for screenshot verification.
    func showPanelForDebug() {
        guard let button = statusItem.button else { return }
        panelController.show(relativeTo: button)
    }

    /// `--show-breakdown` launch argument: opens the breakdown window without a
    /// click, for smoke/screenshot verification.
    /// Debug hook (`--show-settings` launch argument) to open Settings
    /// without a click, e.g. for window-geometry verification.
    func showSettingsForDebug() {
        settingsController.show()
    }

    func showBreakdownForDebug() {
        showBreakdown()
    }

    /// `--dump-status` writes status-item geometry + view state to /tmp for
    /// verification runs.
    func dumpStatusForDebug() {
        let button = statusItem.button
        let selected = environment.settings.selectedTab
        let record = environment.store.record(for: selected)
        let histogramKeys = record.snapshot?.histograms.keys.map(\.rawValue).sorted() ?? []
        let lines = [
            "length=\(statusItem.length)",
            "buttonFrame=\(button?.frame ?? .zero)",
            "windowFrame=\(button?.window?.frame ?? .zero)",
            "dailyTimeframe=\(environment.settings.dailyTimeframe.rawValue)",
            "selectedTab=\(selected.rawValue)",
            "histograms[\(selected.rawValue)]=\(histogramKeys.joined(separator: ","))",
            "dailyBuckets=\(record.snapshot?.dailyUsage.count ?? -1)",
        ]
        try? lines.joined(separator: "\n").write(
            toFile: "/tmp/pulse-status.txt", atomically: true, encoding: .utf8
        )
    }

    @objc private func didClickStatusItem() {
        hideHoverPill()
        guard let button = statusItem.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            panelController.toggle(relativeTo: button)
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Refresh Now", action: #selector(refreshNow), keyEquivalent: "r")
        menu.addItem(withTitle: "Usage Breakdown…", action: #selector(openBreakdownItem), keyEquivalent: "b")
        menu.addItem(withTitle: "Settings…", action: #selector(openSettingsItem), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Pulse", action: #selector(quit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }

        // Assigning a menu makes the next click show it; detach right after so
        // left-clicks keep toggling the panel.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func refreshNow() {
        environment.scheduler.refreshAll()
    }

    @objc private func openSettingsItem() {
        showSettings()
    }

    @objc private func openBreakdownItem() {
        showBreakdown()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func showSettings() {
        settingsController.show()
    }

    /// Opens the breakdown window, landing on the provider the panel last showed
    /// (when it's breakdown-capable; otherwise the window keeps its own default).
    private func showBreakdown() {
        breakdownController.show(initialProvider: environment.settings.selectedTab)
    }
}
