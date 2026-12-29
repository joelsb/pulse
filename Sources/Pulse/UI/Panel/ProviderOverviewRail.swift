import SwiftUI

/// Vertically scrollable overview rail of every enabled provider and account,
/// grouped by provider family. Selecting any row focuses its full card stack
/// in the inspector beside it, so the panel scales past 4 accounts without
/// dropping providers or overflowing screen width.
struct ProviderOverviewRail: View {
    struct Group: Equatable, Identifiable {
        let title: String
        let providers: [ProviderID]
        var id: String { title }
    }

    let providers: [ProviderID]
    let selection: ProviderID
    let environment: AppEnvironment
    let store: UsageStore
    let settings: SettingsStore
    let select: (ProviderID) -> Void

    @AppStorage(AccountCostStore.periodKey) private var period = CostPeriod.week

    var body: some View {
        let badges = ProviderBrandBadge.accountBadges(for: providers)
        VStack(alignment: .leading, spacing: Layout.cardGap) {
            ForEach(Self.grouped(providers)) { group in
                VStack(alignment: .leading, spacing: 5) {
                    Text(group.title.uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    ForEach(group.providers) { id in
                        ProviderOverviewRow(
                            id: id,
                            accountNumber: badges[id],
                            name: environment.displayName(for: id),
                            record: store.record(for: id),
                            direction: settings.gaugeDirection,
                            showPaceMarker: settings.showPaceMarker,
                            isSelected: id == selection,
                            cost: cost(of: id),
                            select: { select(id) }
                        )
                    }
                }
            }
        }
    }

    private func cost(of id: ProviderID) -> String? {
        guard let costs = environment.accountCosts.costs, let key = environment.accountCosts.keys[id] else { return nil }
        return Formatters.groupedMoney(costs.cost(of: key, in: period).total)
    }

    /// Groups providers by family while preserving their canonical order.
    /// `nonisolated`: `View` makes statics main-actor bound, and an off-main caller then traps in the closure below.
    nonisolated static func grouped(_ providers: [ProviderID]) -> [Group] {
        var order: [String] = []
        var buckets: [String: [ProviderID]] = [:]
        for id in providers {
            let title = familyName(for: id)
            if buckets[title] == nil {
                order.append(title)
                buckets[title] = []
            }
            buckets[title, default: []].append(id)
        }
        return order.map { Group(title: $0, providers: buckets[$0] ?? []) }
    }

    nonisolated static func familyName(for id: ProviderID) -> String {
        if id.isClaudeAccount || id.isClaudeConnected { return "Claude" }
        if id.isCodexFamily { return "Codex" }
        if id.isGeminiFamily { return "Antigravity" }
        switch id {
        case .cursor: return "Cursor"
        case .copilot: return "Copilot"
        case .grok: return "Grok"
        default: return id.rawValue.capitalized
        }
    }

    nonisolated static func paceMarker(
        for window: LimitWindow,
        showPaceMarker: Bool,
        now: Date = .now
    ) -> Double? {
        showPaceMarker ? window.elapsedFraction(now: now) : nil
    }
}

private struct ProviderOverviewRow: View {
    let id: ProviderID
    let accountNumber: Int?
    let name: String
    let record: ProviderRecord
    let direction: SettingsStore.GaugeDirection
    let showPaceMarker: Bool
    let isSelected: Bool
    /// What the account cost in the chosen period; nil when nothing is saved for it.
    let cost: String?
    let select: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ProviderBrandLogoView(id: id, accountNumber: accountNumber, size: 14)

                    Text(name)
                        .font(Typo.tabLabel)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let plan = record.snapshot?.plan, !plan.isEmpty {
                        Text(plan)
                            .font(Typo.footer)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let cost {
                        Text(cost)
                            .font(Typo.captionValue)
                            .foregroundStyle(.primary)
                            .fixedSize()
                            .contentTransition(.numericText())
                            .animation(Motion.numberTick, value: cost)
                            .accessibilityLabel("AI cost \(cost)")
                    }
                }

                statusContent
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
                    .fill(isSelected ? PulseColor.pillFill : (isHovered ? PulseColor.cardFillHover : PulseColor.cardFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? PulseColor.info.opacity(0.85) : PulseColor.hairline.opacity(0.5),
                        lineWidth: isSelected ? 1.5 : 0.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .opacity(record.isStale ? 0.65 : 1)
        .onHover { hovering in
            withAnimation(Motion.hover) { isHovered = hovering }
        }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch record.displayState {
        case .loading:
            Text("Reading…")
                .font(Typo.footer)
                .foregroundStyle(.secondary)
        case .notConnected:
            Text("Not connected")
                .font(Typo.footer)
                .foregroundStyle(.secondary)
        case .error(let error):
            Text(error.userMessage)
                .font(Typo.footer)
                .foregroundStyle(PulseColor.warnStrong)
                .lineLimit(1)
        case .data:
            if let snapshot = record.snapshot {
                metrics(for: snapshot)
            } else {
                Text("No data")
                    .font(Typo.footer)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func metrics(for snapshot: UsageSnapshot) -> some View {
        let pair = ProviderGlanceCard.windows(for: snapshot)
        if let primary = pair.ring, let secondary = pair.bar {
            HStack(alignment: .top, spacing: 8) {
                miniBar(label: shortLabel(for: primary, fallback: "5h"), window: primary)
                miniBar(label: shortLabel(for: secondary, fallback: "Weekly"), window: secondary)
            }
        } else if let only = pair.ring ?? pair.bar {
            miniBar(label: shortLabel(for: only, fallback: "Quota"), window: only)
        } else {
            Text(snapshot.statusNotes.first ?? "No limits reported")
                .font(Typo.footer)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func miniBar(label: String, window: LimitWindow) -> some View {
        let displayed = direction.displayValue(utilization: window.utilization)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label)
                    .font(Typo.footer)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(Formatters.percent(displayed))
                    .font(Typo.captionValue)
                    .foregroundStyle(PulseColor.threshold(utilization: window.utilization))
            }
            GaugeBar(
                utilization: window.utilization,
                paceMarker: ProviderOverviewRail.paceMarker(for: window, showPaceMarker: showPaceMarker),
                direction: direction
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shortLabel(for window: LimitWindow, fallback: String) -> String {
        let lower = window.title.lowercased()
        if lower.contains("5-hour") || lower.contains("session") { return "5h" }
        if lower.contains("weekly") { return "Weekly" }
        if lower.contains("quota") { return "Quota" }
        return fallback
    }
}
