import Observation
import SwiftUI

/// Presentation state bridged from the AppKit panel controller into SwiftUI.
@MainActor
@Observable
final class PanelState {
    var isPresented = false
    /// Height budget for the whole panel (screen-derived, set by the controller).
    var maxPanelHeight: CGFloat = 700
    /// Width budget for the whole panel (screen-derived, set by the controller).
    /// Columns layout can ask for more than a screen holds; the controller
    /// clamps and the view drops columns to fit rather than overflowing.
    var maxPanelWidth: CGFloat = 1400
}

/// Everything inside the glass: tab bar, card stack, footer, bottom bar.
/// The window is static at its final frame — all enter/exit motion happens here
/// (scale anchored .top + opacity + small upward offset).
struct PanelRootView: View {
    let environment: AppEnvironment
    let state: PanelState
    let onHeightChange: (CGFloat) -> Void
    let onWidthChange: (CGFloat) -> Void
    let onClose: () -> Void
    let onOpenSettings: () -> Void
    let onOpenBreakdown: () -> Void

    @State private var slideDirection: CGFloat = 0
    @State private var cardsHeight: CGFloat = 400
    @State private var railHeight: CGFloat = 400

    private var settings: SettingsStore { environment.settings }
    private var store: UsageStore { environment.store }

    private var tabs: [ProviderID] {
        PanelTabs.visible(enabled: settings.enabledProviders)
    }

    /// Width of one provider column: the same content width a single tab gets,
    /// so cards render identically in both layouts.
    private var columnWidth: CGFloat { Layout.panelWidth - 2 * Layout.panelPadding }

    /// Providers actually drawn side by side, clamped to what the screen can
    /// hold at one full-width column each.
    private var columns: [ProviderID] {
        let usable = state.maxPanelWidth - 2 * Layout.panelPadding - systemWidth + Layout.cardGap
        let fits = max(Int(usable / (columnWidth + Layout.cardGap)), 1)
        return Array(tabs.prefix(fits))
    }

    private var isColumns: Bool { settings.panelLayout == .columns && tabs.count > 1 }

    /// Simple view: one ring + weekly bar per provider, CPU and memory for the
    /// machine, nothing else. Independent of `panelLayout` - it is always
    /// side by side, because three cards this short have nothing to gain from
    /// a tab bar hiding two of them.
    private var isSimple: Bool { settings.panelMode == .simple }

    /// Providers drawn in the simple view, clamped to what the screen holds.
    private var glanceColumns: [ProviderID] {
        let usable = state.maxPanelWidth - 2 * Layout.panelPadding - systemWidth + Layout.cardGap
        let fits = max(Int(usable / (Layout.glanceColumnWidth + Layout.cardGap)), 1)
        return Array(tabs.prefix(fits))
    }

    /// Whether the machine-stats sidebar is drawn. It sits left of the
    /// providers in both layouts - with a single provider tab that means left
    /// of that one tab, which is exactly the arrangement that makes it useful
    /// while an agent is running.
    private var showsSystem: Bool { settings.showSystemStats }

    /// Horizontal budget the sidebar takes out of the panel, gap included.
    private var systemWidth: CGFloat {
        showsSystem ? Layout.systemColumnWidth + Layout.cardGap : 0
    }

    /// Nil only when every account's Panel switch is off.
    private var selection: ProviderID {
        PanelTabs.selection(selected: settings.selectedTab, tabs: tabs) ?? settings.selectedTab
    }

    private var hasTabs: Bool { !tabs.isEmpty }

    var body: some View {
        // The tree only exists while presented: TimelineViews, tasks, and
        // store observation must not burn cycles behind an ordered-out window.
        ZStack(alignment: .top) {
            if state.isPresented {
                content
                    .frame(width: contentWidth)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                        onHeightChange(height)
                    }
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                        onWidthChange(width)
                    }
                    .background(keyboardShortcuts)
                    .task {
                        while !Task.isCancelled {
                            await environment.reloadAccountCosts()
                            try? await Task.sleep(for: .seconds(60))
                        }
                    }
                    .transition(panelTransition)
            } else {
                Color.clear.frame(width: contentWidth, height: 1)
            }
        }
    }

    /// Panel width: the optional stats sidebar, plus either the overview rail
    /// + inspector (multi-account) or a single column (tabbed / single account).
    private var contentWidth: CGFloat {
        if isSimple, hasTabs {
            let count = CGFloat(glanceColumns.count)
            return count * Layout.glanceColumnWidth + (count - 1) * Layout.cardGap
                + 2 * Layout.panelPadding + systemWidth
        }
        guard hasTabs, isColumns else { return Layout.panelWidth + systemWidth }
        return Layout.overviewRailWidth + Layout.cardGap + columnWidth
            + 2 * Layout.panelPadding + systemWidth
    }

    /// Origin-aware enter/exit: grows out of the status item (scale anchored
    /// .top + opacity + small upward offset); Reduce Motion gets a plain fade.
    private var panelTransition: AnyTransition {
        guard !Motion.reduceMotion else { return .opacity }
        return .scale(scale: 0.96, anchor: .top)
            .combined(with: .opacity)
            .combined(with: .offset(y: -8))
    }

    private var content: some View {
        VStack(spacing: Layout.cardGap) {
            HStack(alignment: .top, spacing: Layout.cardGap) {
                if showsSystem {
                    SystemColumn(
                        monitor: environment.system,
                        showProcesses: settings.showSystemProcesses,
                        isCompact: isSimple
                    )
                }

                if !hasTabs {
                    NoPanelAccountsView(openSettings: onOpenSettings)
                        .frame(width: columnWidth)
                } else if isSimple {
                    glanceArea
                } else if isColumns {
                    columnArea
                } else {
                    VStack(spacing: Layout.cardGap) {
                        ProviderTabBar(
                            providers: tabs,
                            names: { environment.displayName(for: $0) },
                            selection: Binding(
                                get: { selection },
                                set: { select($0, keyboard: false) }
                            )
                        )

                        cardArea
                        // No trailing Spacer: this VStack's height is measured
                        // and becomes the window height, and a Spacer expands
                        // to the proposed (window) height, pinning the panel at
                        // whatever size it once reached. Same defect as the one
                        // documented in SystemColumn.
                    }
                    .frame(width: columnWidth)
                }
            }

            PanelFooter(store: store) {
                environment.scheduler.refreshAll()
            }

            PanelBottomBar(
                providerName: hasTabs ? environment.descriptor(for: selection).name : "Accounts",
                mode: settings.panelMode,
                openProvider: {
                    guard hasTabs else { return onOpenSettings() }
                    environment.openProvider(selection)
                    onClose()
                },
                toggleMode: toggleMode,
                openBreakdown: onOpenBreakdown,
                openSettings: onOpenSettings,
                minimize: onClose,
                quit: { NSApp.terminate(nil) }
            )
        }
        .padding(Layout.panelPadding)
    }

    /// The simple view's provider area. Deliberately NOT wrapped in a
    /// ScrollView: the whole point is that it fits, and a scroll view here
    /// would reintroduce the measured-height fight the columns layout has to
    /// manage. If it ever stops fitting, that is a signal the view has grown
    /// past its brief.
    private var glanceArea: some View {
        let badges = ProviderBrandBadge.accountBadges(for: glanceColumns)
        return HStack(alignment: .top, spacing: Layout.cardGap) {
            ForEach(glanceColumns) { provider in
                VStack(spacing: Layout.cardGap) {
                    ProviderColumnHeader(
                        providerID: provider,
                        accountNumber: badges[provider],
                        name: environment.displayName(for: provider),
                        isActive: provider == selection,
                        select: { withAnimation(Motion.tabPill) { settings.selectedTab = provider } },
                        open: {
                            environment.openProvider(provider)
                            onClose()
                        }
                    )

                    ProviderGlanceCard(
                        descriptor: environment.displayDescriptor(for: provider),
                        record: store.record(for: provider),
                        settings: settings,
                        openSettings: onOpenSettings
                    )
                    // NO trailing Spacer. This tree is measured and becomes the
                    // window height (see SystemColumn and
                    // scripts/check-panel-height.py); HStack(alignment: .top)
                    // already top-aligns the columns.
                }
                .frame(width: Layout.glanceColumnWidth)
            }
        }
    }

    private func toggleMode() {
        withAnimation(Motion.tabPill) {
            settings.panelMode = settings.panelMode == .simple ? .full : .simple
        }
    }

    /// Overview rail + focused inspector: every enabled provider and account
    /// lives in the vertically scrollable middle rail (never dropped when
    /// accounts exceed screen width), and selecting any row focuses its full
    /// detail stack on the right.
    private var columnArea: some View {
        let chromeHeight: CGFloat = 172 // footer + bottom bar + paddings
        let budget = max(state.maxPanelHeight - chromeHeight, 240)
        let areaHeight = min(max(railHeight, cardsHeight), budget)

        return HStack(alignment: .top, spacing: Layout.cardGap) {
            ScrollView {
                ProviderOverviewRail(
                    providers: tabs,
                    selection: selection,
                    environment: environment,
                    store: store,
                    settings: settings,
                    select: { select($0, keyboard: false) }
                )
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    railHeight = height
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.automatic)
            .frame(width: Layout.overviewRailWidth, height: areaHeight)
            .animation(nil, value: areaHeight)

            VStack(spacing: Layout.cardGap) {
                let badges = ProviderBrandBadge.accountBadges(for: tabs)
                ProviderColumnHeader(
                    providerID: selection,
                    accountNumber: badges[selection],
                    name: environment.displayName(for: selection),
                    isActive: true,
                    select: {},
                    open: {
                        environment.openProvider(selection)
                        onClose()
                    }
                )

                ScrollView {
                    ProviderDetailView(
                        descriptor: environment.displayDescriptor(for: selection),
                        record: store.record(for: selection),
                        settings: settings,
                        accountCosts: environment.accountCosts,
                        retry: { environment.scheduler.refreshAll() },
                        openSettings: onOpenSettings
                    )
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                        cardsHeight = height + Layout.tabBarHeight + Layout.cardGap
                    }
                    .id(selection)
                    .transition(tabTransition)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never)
            }
            .frame(width: columnWidth, height: areaHeight)
            .animation(nil, value: areaHeight)
        }
    }

    private var cardArea: some View {
        let chromeHeight: CGFloat = 200 // tab bar + footer + bottom bar + paddings
        let budget = max(state.maxPanelHeight - chromeHeight, 240)

        return ScrollView {
            ProviderDetailView(
                descriptor: environment.displayDescriptor(for: selection),
                record: store.record(for: selection),
                settings: settings,
                accountCosts: environment.accountCosts,
                retry: { environment.scheduler.refreshAll() },
                openSettings: onOpenSettings
            )
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                cardsHeight = height
            }
            .id(selection)
            .transition(tabTransition)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Hidden: the transient height race during tab transitions otherwise
        // flashes an overlay scroll bar for a frame.
        .scrollIndicators(.never)
        .frame(height: min(cardsHeight, budget))
        .animation(nil, value: cardsHeight)
    }

    private var tabTransition: AnyTransition {
        guard slideDirection != 0, !Motion.reduceMotion else {
            return .opacity.animation(.easeInOut(duration: 0.12))
        }
        return .asymmetric(
            insertion: .offset(x: slideDirection * 12).combined(with: .opacity)
                .animation(Motion.tabContentIn),
            removal: .offset(x: -slideDirection * 8).combined(with: .opacity)
                .animation(Motion.tabContentOut)
        )
    }

    private func select(_ id: ProviderID, keyboard: Bool) {
        guard id != selection else { return }
        let oldIndex = tabs.firstIndex(of: selection) ?? 0
        let newIndex = tabs.firstIndex(of: id) ?? 0
        // Keyboard-triggered switches get crossfade only (Motion rule 4).
        slideDirection = keyboard ? 0 : CGFloat(newIndex > oldIndex ? 1 : -1)
        withAnimation(Motion.tabPill) {
            settings.selectedTab = id
        }
    }

    private func cycleTab(_ step: Int) {
        guard let index = tabs.firstIndex(of: selection) else { return }
        let next = (index + step + tabs.count) % tabs.count
        select(tabs[next], keyboard: true)
    }

    /// Hidden buttons carrying the panel's keyboard shortcuts (the panel is key
    /// without activating the app, so these fire while another app keeps focus).
    private var keyboardShortcuts: some View {
        Group {
            Button("") { onClose() }.keyboardShortcut(.cancelAction)
            Button("") { environment.scheduler.refreshAll() }.keyboardShortcut("r", modifiers: .command)
            Button("") { onOpenSettings() }.keyboardShortcut(",", modifiers: .command)
            Button("") { onOpenBreakdown() }.keyboardShortcut("b", modifiers: .command)
            Button("") { toggleMode() }.keyboardShortcut("e", modifiers: .command)
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
            Button("") { cycleTab(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { cycleTab(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { cycleTab(1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { cycleTab(-1) }.keyboardShortcut(.upArrow, modifiers: [])
            ForEach(Array(tabs.prefix(9).enumerated()), id: \.offset) { index, id in
                Button("") { select(id, keyboard: true) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}


/// Shown instead of tabs when every account's Panel switch is off: says why
/// the panel is empty and leads back to the switches.
struct NoPanelAccountsView: View {
    let openSettings: () -> Void

    var body: some View {
        CardView {
            VStack(spacing: 10) {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text(PanelTabs.emptyMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Open Settings > Accounts", action: openSettings)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }
}
